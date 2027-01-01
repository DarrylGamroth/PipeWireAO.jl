import Libdl

"""Return whether the loaded PipeWireAO library supports node timing batches."""
function supports_node_timing()
    return Libdl.dlopen(LibPipeWire.libpipewire_ao) do library
        Libdl.dlsym_e(library, :pw_stream_set_profile_buffer) != C_NULL &&
            Libdl.dlsym_e(library, :pw_ndarray_filter_set_profile_buffer) != C_NULL
    end
end

"""
    PipeWireAO.set_profile_buffer!(node, words)

Attach a single-writer SPA profiler timing buffer, or detach it with `nothing`.
The node retains the storage. The main loop sets `words[2]` to one while
tracing is paused. Writers read it atomically once per invocation. Never resize it or change the dictionary after
attachment. Call before connecting an ndarray filter. For a stream, stop the
loop or hold its thread loop lock.
"""
function set_profile_buffer!(node::Union{Stream,NdArrayFilter}, words::Union{Nothing,Vector{UInt64}})
    storage = isnothing(words) ? Ptr{UInt64}(C_NULL) : words
    count = isnothing(words) ? 0 : length(words)
    lock(node.state_lock) do
        handle = _require_open(node)
        if node isa NdArrayFilter
            node.connected && throw(InvalidStateException("filter is already connected", :connected))
            _require_owner_thread(node, "set_profile_buffer!")
            result = @ccall LibPipeWire.libpipewire_ao.pw_ndarray_filter_set_profile_buffer(
                handle::Ptr{LibPipeWire.pw_ndarray_filter}, storage::Ptr{UInt64},
                count::Csize_t,
            )::Cint
        else
            result = @ccall LibPipeWire.libpipewire_ao.pw_stream_set_profile_buffer(
                handle::Ptr{LibPipeWire.pw_stream}, storage::Ptr{UInt64}, count::Csize_t,
            )::Cint
        end
        result < 0 && throw(SystemError("attach profiler buffer", -result))
        node.profile_buffer = words
    end
    return node
end

"""Return whether the loaded SDK accepts cumulative latency snapshots."""
function supports_latency_monitor()
    return Libdl.dlopen(LibPipeWire.libpipewire_ao) do library
        Libdl.dlsym_e(library, :pw_stream_set_latency_buffer) != C_NULL
    end
end

"""
    PipeWireAO.set_latency_buffer!(stream, words)

Attach fixed SPA latency snapshot storage independently of detailed timing.
Hold the thread loop lock or attach before starting the loop. Keep the vector
size fixed. Pass `nothing` to detach.
"""
function set_latency_buffer!(stream::Stream, words::Union{Nothing,Vector{UInt64}})
    storage = isnothing(words) ? Ptr{UInt64}(C_NULL) : words
    count = isnothing(words) ? 0 : length(words)
    lock(stream.state_lock) do
        handle = _require_open(stream)
        result = @ccall LibPipeWire.libpipewire_ao.pw_stream_set_latency_buffer(
            handle::Ptr{LibPipeWire.pw_stream}, storage::Ptr{UInt64}, count::Csize_t,
        )::Cint
        result < 0 && throw(SystemError("attach latency snapshot", -result))
        stream.latency_buffer = words
    end
    return stream
end
