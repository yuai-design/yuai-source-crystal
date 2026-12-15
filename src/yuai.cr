require "json"

module Yuai
  @[Link("yuai")]
  lib LibYuai
    type VmHandle = Void*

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
    fun yuai_vm_free(vm : VmHandle) : Void
    fun yuai_string_free(ptr : LibC::Char*) : Void
    fun yuai_bytes_free(ptr : UInt8*, len : LibC::SizeT) : Void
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

    def finalize
      LibYuai.yuai_vm_free(@handle) unless @handle.null?
    end
  end
end
