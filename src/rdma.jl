"""
    RDMAPool(capacities)

Create device allocations of the given byte capacities on the current CUDA
primary context. Requires a GPUDirect-enabled PipeWireAO build. Serialize
operations on a dedicated coordinator. Call `close` after peer deregistration
and release of every exported descriptor. There is no automatic finalizer.
"""
mutable struct RDMAPool
    handle::Ptr{LibPipeWire.pw_rdma_pool}
    ports::Vector{LibPipeWire.pw_rdma_port}
    active::Bool

    function RDMAPool(capacities)
        sizes = collect(UInt32, capacities)
        2 <= length(sizes) <= 4096 || throw(ArgumentError("expected 2 to 4096 slots"))
        ports = Vector{LibPipeWire.pw_rdma_port}(undef, length(sizes))
        handle = Ref{Ptr{LibPipeWire.pw_rdma_pool}}(C_NULL)
        _check_result(:pw_rdma_pool_new,
            LibPipeWire.pw_rdma_pool_new(sizes, length(sizes), handle))
        return new(handle[], ports, false)
    end
end

Base.isopen(pool::RDMAPool) = pool.handle != C_NULL

function Base.close(pool::RDMAPool)
    isopen(pool) || return nothing
    pool.active && throw(InvalidStateException("active RDMA frame", :active))
    _check_result(:pw_rdma_pool_destroy, LibPipeWire.pw_rdma_pool_destroy(pool.handle))
    pool.handle = C_NULL
    return nothing
end

"""Duplicate a one-based allocation's DMA-BUF file descriptor. The caller owns it."""
function export_dmabuf(pool::RDMAPool, index::Integer)
    checkbounds(pool.ports, index)
    return _check_result(:pw_rdma_pool_export,
        LibPipeWire.pw_rdma_pool_export(pool.handle, index - 1))
end

"""
    with_rdma_frame(f, pool, inputs, outputs, sizes, alignments; peer_complete)

Borrow FD-only FilterBuffer tuples for one synchronous call. Supply the negotiated
byte sizes and alignments in input then output order. Set `peer_complete` only
after observing peer completion. Keep the buffers dequeued and exclusively owned.
The callback receives a borrowed CUDA stream handle followed by two tuples of
device addresses. Submit all work on this stream or join it there before
returning. Never retain or destroy the stream. Return true to publish
or false to reject. Never retain addresses or access them as host pointers.
On a finish error quarantine the loans and stop the peer before closing the pool.
"""
function with_rdma_frame(f, pool::RDMAPool,
        inputs::Tuple{Vararg{FilterBuffer}}, outputs::Tuple{Vararg{FilterBuffer}},
        sizes::Tuple, alignments::Tuple; peer_complete::Bool)
    pool.active && throw(InvalidStateException("active RDMA frame", :active))
    buffers = (inputs..., outputs...)
    length(buffers) == length(sizes) == length(alignments) <= length(pool.ports) ||
        throw(DimensionMismatch("RDMA ports and extents differ"))
    GC.@preserve pool buffers begin
        for (i, buffer) in enumerate(buffers)
            native = unsafe_load(_require_available(buffer)).buffer
            pool.ports[i] = LibPipeWire.pw_rdma_port(native, sizes[i], alignments[i], 0, 0)
        end
        _check_result(:pw_rdma_begin_stream, LibPipeWire.pw_rdma_begin_stream(
            pool.handle, pool.ports, length(inputs), length(outputs), peer_complete))
        pool.active = true
        publish = false
        try
            sources = ntuple(i -> pool.ports[i].address, length(inputs))
            targets = ntuple(i -> pool.ports[length(inputs) + i].address, length(outputs))
            publish = f(pool.ports[1].stream, sources, targets)::Bool
        finally
            pool.active = false
            _check_result(:pw_rdma_finish, LibPipeWire.pw_rdma_finish(pool.handle, publish))
        end
        return publish
    end
end

# This separate C entry point never calls the host array processor.
function _device_process(cookie::Ptr{T}, stream::UInt64,
        inputs::Ptr{LibPipeWire.pw_ndarray_filter_buffer}, n_inputs::UInt32,
        outputs::Ptr{LibPipeWire.pw_ndarray_filter_buffer}, n_outputs::UInt32)::Cint where {T<:NdArrayFilter}
    cookie == C_NULL && return _NDARRAY_FILTER_CALLBACK_ERROR
    filter = unsafe_pointer_to_objref(cookie)::T
    try
        iszero(stream) && throw(ArgumentError("device completion stream required"))
        filter.callbacks.on_process(stream,
            NdArrayFilterBuffers{false}(Ptr{Cvoid}(inputs), n_inputs),
            NdArrayFilterBuffers{true}(Ptr{Cvoid}(outputs), n_outputs))
        return Cint(0)
    catch error
        _record_ndarray_filter_callback_error(filter, error)
        return _NDARRAY_FILTER_CALLBACK_ERROR
    end
end

@noinline function _device_process_pointer(::Type{T}) where {T<:NdArrayFilter}
    return @cfunction(_device_process, Cint,
        (Ptr{T}, UInt64, Ptr{LibPipeWire.pw_ndarray_filter_buffer}, UInt32,
            Ptr{LibPipeWire.pw_ndarray_filter_buffer}, UInt32))
end

"""Submit a device copy between disjoint, valid loans held through stream completion."""
function unsafe_rdma_copy!(stream::UInt64, dst::UInt64, src::UInt64, bytes::Integer)
    _check_result(:pw_rdma_device_copy,
        LibPipeWire.pw_rdma_device_copy(stream, dst, src, UInt32(bytes)))
    return nothing
end
