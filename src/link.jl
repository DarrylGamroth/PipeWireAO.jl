function _link_serial(object::Global)
    0 < object.id < typemax(UInt32) || throw(ArgumentError("invalid endpoint global ID"))
    value = get(object.properties, "object.serial", "")
    serial = tryparse(UInt64, value; base=10)
    if serial === nothing || iszero(serial) || !all(isdigit, value)
        throw(ArgumentError("missing or invalid object.serial for global $(object.id)"))
    end
    return serial
end

"""
    LinkEndpoint(node::Global, port::Global)

Capture a Node and one of its Ports at selection time. The global IDs, 64-bit
object serials and direction are copied, independently of the property dictionaries.
Use both globals from the same registry snapshot. Discard selections on reconnect.
"""
struct LinkEndpoint
    node_id::UInt32
    node_serial::UInt64
    port_id::UInt32
    port_serial::UInt64
    direction::Direction

    function LinkEndpoint(node::Global, port::Global)
        node.type == NODE_INTERFACE || throw(ArgumentError("expected a Node global"))
        port.type == PORT_INTERFACE || throw(ArgumentError("expected a Port global"))
        get(port.properties, "node.id", "") == string(node.id) ||
            throw(ArgumentError("Port $(port.id) does not belong to Node $(node.id)"))
        direction = get(port.properties, "port.direction", "")
        direction in ("in", "out") || throw(ArgumentError("missing or invalid port.direction"))
        return new(node.id, _link_serial(node), port.id, _link_serial(port),
            direction == "out" ? DIRECTION_OUTPUT : DIRECTION_INPUT)
    end
end

function _check_link_endpoint(objects, endpoint::LinkEndpoint)
    node = get(objects, endpoint.node_id, nothing)
    port = get(objects, endpoint.port_id, nothing)
    node === nothing && throw(ArgumentError("selected Node $(endpoint.node_id) is absent"))
    port === nothing && throw(ArgumentError("selected Port $(endpoint.port_id) is absent"))
    LinkEndpoint(node, port) == endpoint ||
        throw(ArgumentError("selected endpoint $(node.id)/$(port.id) has changed"))
    return nothing
end

function _create_link(registry, output, input, properties, callbacks)
    lock(registry.state_lock) do
        _require_open(registry)
    end
    state = registry.callback_state
    lock(state.lock) do
        state.error[] === nothing || throw(state.error[])
        state.active || throw(InvalidStateException("registry tracking has stopped", :stopped))
        _check_link_endpoint(state.globals, output)
        _check_link_endpoint(state.globals, input)
    end
    return create_object(registry.core, LINK_FACTORY, Link; properties, callbacks...)
end

"""
    create_link(registry::Registry, output::LinkEndpoint, input::LinkEndpoint;
                properties=nothing, callbacks...) -> Link

Check both selections against the registry's current tracked globals, then submit
a non-lingering Link on its core. Supply additional string pairs such as
`"object.path"` and `"link.passive"` through `properties`. The four endpoint keys
are reserved. Callbacks and asynchronous errors follow [`create_object`](@ref).
Close the returned proxy before its core.

On a MainLoop call from the owner thread. On a ThreadLoop the helper holds the
recursive loop lock across validation and submission. No round trip is performed.
The registry must still be tracking globals. A stale selection raises ArgumentError
before submission. A remote change can still race the request, so verify binding,
negotiated format and lifetime before admitting the Link.
"""
function create_link(
    registry::Registry, output::LinkEndpoint, input::LinkEndpoint;
    properties=nothing, callbacks...,
)
    output.direction == DIRECTION_OUTPUT || throw(ArgumentError("expected an output Port"))
    input.direction == DIRECTION_INPUT || throw(ArgumentError("expected an input Port"))
    entries = Dict(
        "link.output.node" => string(output.node_id),
        "link.output.port" => string(output.port_id),
        "link.input.node" => string(input.node_id),
        "link.input.port" => string(input.port_id),
    )
    if properties !== nothing
        for (key, value) in properties
            name = String(key)
            haskey(entries, name) && throw(ArgumentError("duplicate Link property $name"))
            entries[name] = String(value)
        end
    end
    get!(entries, "object.linger", "false") == "false" ||
        throw(ArgumentError("create_link requires object.linger=false"))

    loop = main_loop(registry.core)
    if loop isa ThreadLoop
        return with_thread_loop_lock(loop) do _
            _create_link(registry, output, input, entries, callbacks)
        end
    end
    return _create_link(registry, output, input, entries, callbacks)
end
