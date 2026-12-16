require "base64"
require "json"

module Yuai
  @[Link("yuai")]
  lib LibYuai
    type VmHandle = Void*

    fun yuai_compile(
      src_ptr : UInt8*,
      src_len : LibC::SizeT,
      out_len : LibC::SizeT*,
    ) : UInt8*

    fun yuai_vm_init(
      bundle_ptr : UInt8*,
      bundle_len : LibC::SizeT,
      route_json : LibC::Char*,
      out_batch_json : LibC::Char**,
    ) : VmHandle

    fun yuai_vm_init_with_target(
      bundle_ptr : UInt8*,
      bundle_len : LibC::SizeT,
      route_json : LibC::Char*,
      target_json : LibC::Char*,
      out_batch_json : LibC::Char**,
    ) : VmHandle

    fun yuai_vm_restore(
      bundle_ptr : UInt8*,
      bundle_len : LibC::SizeT,
      snap_ptr : UInt8*,
      snap_len : LibC::SizeT,
    ) : VmHandle

    fun yuai_vm_set_target(vm : VmHandle, target_json : LibC::Char*) : LibC::Char*
    fun yuai_vm_dispatch(vm : VmHandle, input_json : LibC::Char*) : LibC::Char*
    fun yuai_vm_tree_json(vm : VmHandle) : LibC::Char*
    fun yuai_vm_stats_json(vm : VmHandle) : LibC::Char*
    fun yuai_vm_snapshot(vm : VmHandle, out_len : LibC::SizeT*) : UInt8*
    fun yuai_snapshot_sign(
      snap_ptr : UInt8*,
      snap_len : LibC::SizeT,
      secret_ptr : UInt8*,
      secret_len : LibC::SizeT,
      out_len : LibC::SizeT*,
    ) : UInt8*
    fun yuai_snapshot_verify(
      signed_ptr : UInt8*,
      signed_len : LibC::SizeT,
      secret_ptr : UInt8*,
      secret_len : LibC::SizeT,
      out_len : LibC::SizeT*,
    ) : UInt8*
    fun yuai_vm_free(vm : VmHandle) : Void
    fun yuai_string_free(ptr : LibC::Char*) : Void
    fun yuai_bytes_free(ptr : UInt8*, len : LibC::SizeT) : Void
  end

  def self.compile(source : String) : Bytes
    slice = source.to_slice
    len = LibC::SizeT.new(0)
    ptr = LibYuai.yuai_compile(slice.to_unsafe, slice.size, pointerof(len))
    raise "Yuai compile failed" if ptr.null?
    bytes = Bytes.new(len)
    bytes.copy_from(ptr, len)
    LibYuai.yuai_bytes_free(ptr, len)
    bytes
  end

  def self.sign_snapshot(snapshot : Bytes, secret : Bytes | String) : Bytes
    sec = secret.is_a?(String) ? secret.to_slice : secret
    len = LibC::SizeT.new(0)
    ptr = LibYuai.yuai_snapshot_sign(snapshot.to_unsafe, snapshot.size, sec.to_unsafe, sec.size, pointerof(len))
    raise "Yuai sign_snapshot failed" if ptr.null?
    bytes = Bytes.new(len)
    bytes.copy_from(ptr, len)
    LibYuai.yuai_bytes_free(ptr, len)
    bytes
  end

  def self.verify_snapshot(signed : Bytes, secret : Bytes | String) : Bytes
    sec = secret.is_a?(String) ? secret.to_slice : secret
    len = LibC::SizeT.new(0)
    ptr = LibYuai.yuai_snapshot_verify(signed.to_unsafe, signed.size, sec.to_unsafe, sec.size, pointerof(len))
    raise "Yuai snapshot signature verification failed" if ptr.null?
    bytes = Bytes.new(len)
    bytes.copy_from(ptr, len)
    LibYuai.yuai_bytes_free(ptr, len)
    bytes
  end

  # Server -> Client VM handoff envelope (`yuai-wire/v1`).
  struct HandoffEnvelope
    include JSON::Serializable

    property version : Int32 = 1
    property bundle_url : String
    @[JSON::Field(emit_null: false)]
    property bundle_hash : String? = nil
    property snapshot : String
    property bridge_url : String
    property mode : String = "hydrate"

    def initialize(
      @bundle_url : String,
      @snapshot : String,
      @bridge_url : String,
      @mode : String = "hydrate",
      @bundle_hash : String? = nil,
      @version : Int32 = 1,
    )
    end
  end

  # External data source binding (queries, streams, commands) for Crystal hosts.
  class Source
    alias Handler = Proc(Hash(String, JSON::Any), JSON::Any)

    getter queries = {} of String => Handler
    getter streams = {} of String => Handler
    getter commands = {} of String => Handler

    def query(name : String, &block : Hash(String, JSON::Any) -> JSON::Any) : self
      @queries[name] = block
      self
    end

    def stream(name : String, &block : Hash(String, JSON::Any) -> JSON::Any) : self
      @streams[name] = block
      self
    end

    def command(name : String, &block : Hash(String, JSON::Any) -> JSON::Any) : self
      @commands[name] = block
      self
    end
  end

  # Stateless `yuai-wire/v1` Source Bridge batch handler (`POST <bridge_url>`).
  # Accepts a JSON string, a `JSON::Any` (`{ "requests": [...] }` or `[...]`),
  # or an `Array(JSON::Any)`, and returns `{ "responses" => [...] }` as `JSON::Any`.
  def self.handle_bridge_batch(
    sources : Hash(String, Source),
    requests_or_envelope : String | JSON::Any | Array(JSON::Any),
  ) : JSON::Any
    parsed = case requests_or_envelope
             when String
               JSON.parse(requests_or_envelope)
             when Array(JSON::Any)
               JSON::Any.new(requests_or_envelope)
             else
               requests_or_envelope
             end

    requests = if arr = parsed.as_a?
                 arr
               elsif h = parsed.as_h?
                 h["requests"]?.try(&.as_a?) || [] of JSON::Any
               else
                 [] of JSON::Any
               end

    responses = [] of JSON::Any

    requests.each do |req_any|
      req = req_any.as_h?
      next unless req
      op = req["op"]?.try(&.as_s?)
      next unless op

      case op
      when "subscribe", "refresh"
        demand_id = req["demand_id"]?.try(&.as_s?) || ""
        source_name = req["source"]?.try(&.as_s?) || ""
        query_name = req["query"]?.try(&.as_s?) || ""
        args = req["args"]?.try(&.as_h?) || {} of String => JSON::Any

        binding = sources[source_name]?
        handler = binding.try { |b| b.queries[query_name]? || b.streams[query_name]? }

        if handler
          begin
            val = handler.call(args)
            responses << JSON::Any.new({
              "type"      => JSON::Any.new("data_result"),
              "demand_id" => JSON::Any.new(demand_id),
              "ok"        => JSON::Any.new(true),
              "value"     => val,
            })
          rescue ex
            responses << JSON::Any.new({
              "type"      => JSON::Any.new("data_result"),
              "demand_id" => JSON::Any.new(demand_id),
              "ok"        => JSON::Any.new(false),
              "value"     => JSON::Any.new(ex.message || ex.to_s),
            })
          end
        else
          responses << JSON::Any.new({
            "type"      => JSON::Any.new("data_result"),
            "demand_id" => JSON::Any.new(demand_id),
            "ok"        => JSON::Any.new(false),
            "value"     => JSON::Any.new("Unbound query #{source_name}.#{query_name}"),
          })
        end
      when "command"
        command_id = req["command_id"]?.try(&.as_i64?) || 0_i64
        source_name = req["source"]?.try(&.as_s?) || ""
        command_name = req["command"]?.try(&.as_s?) || ""
        args = req["args"]?.try(&.as_h?) || {} of String => JSON::Any

        handler = sources[source_name]?.try(&.commands[command_name]?)
        if handler
          begin
            val = handler.call(args)
            responses << JSON::Any.new({
              "type"       => JSON::Any.new("command_result"),
              "command_id" => JSON::Any.new(command_id),
              "ok"         => JSON::Any.new(true),
              "value"      => val,
            })
          rescue ex
            responses << JSON::Any.new({
              "type"       => JSON::Any.new("command_result"),
              "command_id" => JSON::Any.new(command_id),
              "ok"         => JSON::Any.new(false),
              "value"      => JSON::Any.new(ex.message || ex.to_s),
            })
          end
        else
          responses << JSON::Any.new({
            "type"       => JSON::Any.new("command_result"),
            "command_id" => JSON::Any.new(command_id),
            "ok"         => JSON::Any.new(false),
            "value"      => JSON::Any.new("Unbound command #{source_name}.#{command_name}"),
          })
        end
      when "unsubscribe"
        # No wire response for unsubscribe.
      end
    end

    JSON::Any.new({"responses" => JSON::Any.new(responses)})
  end

  struct Target
    include JSON::Serializable

    property port : String
    property form : String
    property scheme : String
    property width : UInt32
    property capabilities : Array(String)

    def initialize(
      @port : String = "garnet",
      @form : String = "desktop",
      @scheme : String = "dark",
      @width : UInt32 = 1460_u32,
      @capabilities : Array(String) = ["hover", "pointer", "rich_layout", "gpu"],
    )
    end
  end

  class VM
    @handle : LibYuai::VmHandle
    getter initial_batch : String?

    def initialize(
      bundle : Bytes,
      route_path : String = "/",
      route_params : Hash(String, String) = {} of String => String,
      target : Target? = nil,
    )
      route_json = {path: route_path, params: route_params}.to_json
      out_batch = Pointer(LibC::Char).null
      @handle = if t = target
                  LibYuai.yuai_vm_init_with_target(
                    bundle.to_unsafe,
                    bundle.size,
                    route_json,
                    t.to_json,
                    pointerof(out_batch)
                  )
                else
                  LibYuai.yuai_vm_init(bundle.to_unsafe, bundle.size, route_json, pointerof(out_batch))
                end
      raise "Failed to initialize Yuai VM" if @handle.null?
      unless out_batch.null?
        @initial_batch = String.new(out_batch)
        LibYuai.yuai_string_free(out_batch)
      end
    end

    private def initialize(@handle : LibYuai::VmHandle)
    end

    def self.restore(bundle : Bytes, snapshot : Bytes) : self
      handle = LibYuai.yuai_vm_restore(bundle.to_unsafe, bundle.size, snapshot.to_unsafe, snapshot.size)
      raise "Failed to restore Yuai VM from snapshot" if handle.null?
      new(handle)
    end

    def set_target(target : Target) : String
      ptr = LibYuai.yuai_vm_set_target(@handle, target.to_json)
      raise "Yuai set_target failed" if ptr.null?
      res = String.new(ptr)
      LibYuai.yuai_string_free(ptr)
      res
    end

    def dispatch(event_json : String) : String
      ptr = LibYuai.yuai_vm_dispatch(@handle, event_json)
      raise "Yuai dispatch failed" if ptr.null?
      res = String.new(ptr)
      LibYuai.yuai_string_free(ptr)
      res
    end

    def dispatch_user_event(node_id : Int, event : String, payload = nil) : String
      dispatch({type: "user_event", node_id: node_id, event: event, payload: payload}.to_json)
    end

    def dispatch_host_event(listener_id : String, payload = nil) : String
      dispatch({type: "host_event", listener_id: listener_id, payload: payload}.to_json)
    end

    def dispatch_data_result(demand_id : String, ok : Bool, value) : String
      dispatch({type: "data_result", demand_id: demand_id, ok: ok, value: value}.to_json)
    end

    def dispatch_stream_delta(demand_id : String, op : String, value) : String
      dispatch({type: "stream_delta", demand_id: demand_id, op: op, value: value}.to_json)
    end

    def dispatch_command_result(command_id : Int, ok : Bool, value) : String
      dispatch({type: "command_result", command_id: command_id, ok: ok, value: value}.to_json)
    end

    def tree_json : String
      ptr = LibYuai.yuai_vm_tree_json(@handle)
      raise "Yuai tree_json failed" if ptr.null?
      res = String.new(ptr)
      LibYuai.yuai_string_free(ptr)
      res
    end

    def stats_json : String
      ptr = LibYuai.yuai_vm_stats_json(@handle)
      raise "Yuai stats_json failed" if ptr.null?
      res = String.new(ptr)
      LibYuai.yuai_string_free(ptr)
      res
    end

    def snapshot : Bytes
      len = LibC::SizeT.new(0)
      ptr = LibYuai.yuai_vm_snapshot(@handle, pointerof(len))
      raise "Yuai snapshot failed" if ptr.null?
      bytes = Bytes.new(len)
      bytes.copy_from(ptr, len)
      LibYuai.yuai_bytes_free(ptr, len)
      bytes
    end

    # Snapshot the VM, sign with `Yuai.sign_snapshot`, base64-encode, and return a `yuai-wire/v1` `HandoffEnvelope`.
    def handoff(
      secret : Bytes | String,
      bundle_url : String,
      bridge_url : String,
      mode : String = "hydrate",
      bundle_hash : String? = nil,
    ) : HandoffEnvelope
      signed = Yuai.sign_snapshot(snapshot, secret)
      HandoffEnvelope.new(
        bundle_url: bundle_url,
        snapshot: Base64.strict_encode(signed),
        bridge_url: bridge_url,
        mode: mode,
        bundle_hash: bundle_hash,
      )
    end

    def finalize
      LibYuai.yuai_vm_free(@handle) unless @handle.null?
    end
  end

  # High-level Crystal source host pairing a `Yuai::VM` with registered `Yuai::Source` handlers.
  class Host
    getter vm : VM
    getter sources : Hash(String, Source)

    def initialize(
      bundle : Bytes,
      @sources : Hash(String, Source) = {} of String => Source,
      route_path : String = "/",
      route_params : Hash(String, String) = {} of String => String,
      target : Target? = nil,
    )
      @vm = VM.new(bundle, route_path: route_path, route_params: route_params, target: target)
    end

    def handoff(
      secret : Bytes | String,
      bundle_url : String,
      bridge_url : String,
      mode : String = "hydrate",
      bundle_hash : String? = nil,
    ) : HandoffEnvelope
      @vm.handoff(secret, bundle_url, bridge_url, mode: mode, bundle_hash: bundle_hash)
    end

    def handle_bridge_batch(requests_or_envelope : String | JSON::Any | Array(JSON::Any)) : JSON::Any
      Yuai.handle_bridge_batch(@sources, requests_or_envelope)
    end
  end
end
