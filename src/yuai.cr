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

    fun yuai_vm_restore(
      bundle_ptr : UInt8*,
      bundle_len : LibC::SizeT,
      snap_ptr : UInt8*,
      snap_len : LibC::SizeT,
    ) : VmHandle

    fun yuai_vm_dispatch(vm : VmHandle, input_json : LibC::Char*) : LibC::Char*
    fun yuai_vm_tree_json(vm : VmHandle) : LibC::Char*
    fun yuai_vm_snapshot(vm : VmHandle, out_len : LibC::SizeT*) : UInt8*
    fun yuai_vm_free(vm : VmHandle) : Void
    fun yuai_string_free(ptr : LibC::Char*) : Void
    fun yuai_bytes_free(ptr : UInt8*, len : LibC::SizeT) : Void
  end

  class VM
    @handle : LibYuai::VmHandle

    def initialize(bundle : Bytes, route_path : String = "/")
      route_json = {path: route_path, params: {} of String => String}.to_json
      out_batch = Pointer(LibC::Char).null
      @handle = LibYuai.yuai_vm_init(bundle.to_unsafe, bundle.size, route_json, pointerof(out_batch))
      raise "Failed to initialize Yuai VM" if @handle.null?
      unless out_batch.null?
        @initial_batch = String.new(out_batch)
        LibYuai.yuai_string_free(out_batch)
      end
    end

    getter initial_batch : String?

    def dispatch(event_json : String) : String
      ptr = LibYuai.yuai_vm_dispatch(@handle, event_json)
      raise "Yuai dispatch failed" if ptr.null?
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
