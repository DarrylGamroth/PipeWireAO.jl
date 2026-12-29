function _merge_mask(previous, delta)
    previous === nothing && return delta.change_mask
    previous.id == delta.id || throw(ArgumentError("cannot merge info for different object IDs"))
    return previous.change_mask | delta.change_mask
end

function _merge_properties(previous, delta, bit)
    delta.change_mask & bit != 0 && return delta.properties
    return previous === nothing ? Dict{String,String}() : previous.properties
end

function _merge_params(previous, delta, bit)
    delta.change_mask & bit != 0 && return delta.params
    return previous === nothing ? ParamInfo[] : previous.params
end

"""
    merge_info(previous, delta)

Apply one owned `on_info` delta in delivery order. Pass `nothing` on the first
event of each binding, including after removal and ID reuse. Otherwise pass
the previous result for the same object. Supports `NodeInfo`, `PortInfo`,
`DeviceInfo`, `LinkInfo`, `ClientInfo` and `FactoryInfo`.

The result accumulates change masks. A set bit replaces its field, including
an explicit clear. The raw `delta` retains its event mask and supplied parameter
descriptors. Treat dictionaries, parameter vectors and Format PODs as read-only:
successive results share these owned values and keep them alive after teardown.

Node port limits and Link endpoints come from the first event. Validate raw
Link endpoints before merging. Port direction and Factory identity fields
come from each event. Different object IDs raise `ArgumentError`. The caller
must reject stale events from a previous binding with the same ID.
"""
function merge_info(previous::Union{Nothing,NodeInfo}, delta::NodeInfo)
    first = something(previous, delta)
    mask = delta.change_mask
    inputs = mask & NODE_CHANGE_INPUT_PORTS != 0 ? delta : previous
    outputs = mask & NODE_CHANGE_OUTPUT_PORTS != 0 ? delta : previous
    state = mask & NODE_CHANGE_STATE != 0 ? delta : previous
    return NodeInfo(
        first.id, first.max_input_ports, first.max_output_ports,
        _merge_mask(previous, delta),
        inputs === nothing ? UInt32(0) : inputs.n_input_ports,
        outputs === nothing ? UInt32(0) : outputs.n_output_ports,
        state === nothing ? NODE_STATE_CREATING : state.state,
        state === nothing ? nothing : state.error,
        _merge_properties(previous, delta, NODE_CHANGE_PROPERTIES),
        _merge_params(previous, delta, NODE_CHANGE_PARAMS),
    )
end

function merge_info(previous::Union{Nothing,PortInfo}, delta::PortInfo)
    return PortInfo(
        delta.id, delta.direction, _merge_mask(previous, delta),
        _merge_properties(previous, delta, PORT_CHANGE_PROPERTIES),
        _merge_params(previous, delta, PORT_CHANGE_PARAMS),
    )
end

function merge_info(previous::Union{Nothing,DeviceInfo}, delta::DeviceInfo)
    return DeviceInfo(
        delta.id, _merge_mask(previous, delta),
        _merge_properties(previous, delta, DEVICE_CHANGE_PROPERTIES),
        _merge_params(previous, delta, DEVICE_CHANGE_PARAMS),
    )
end

function merge_info(previous::Union{Nothing,LinkInfo}, delta::LinkInfo)
    first = something(previous, delta)
    state = delta.change_mask & LINK_CHANGE_STATE != 0 ? delta : previous
    format = delta.change_mask & LINK_CHANGE_FORMAT != 0 ? delta : previous
    return LinkInfo(
        first.id, first.output_node_id, first.output_port_id, first.input_node_id,
        first.input_port_id, _merge_mask(previous, delta),
        state === nothing ? LINK_STATE_INIT : state.state,
        state === nothing ? nothing : state.error,
        format === nothing ? nothing : format.format,
        _merge_properties(previous, delta, LINK_CHANGE_PROPERTIES),
    )
end

function merge_info(previous::Union{Nothing,ClientInfo}, delta::ClientInfo)
    return ClientInfo(
        delta.id, _merge_mask(previous, delta),
        _merge_properties(previous, delta, CLIENT_CHANGE_PROPERTIES),
    )
end

function merge_info(previous::Union{Nothing,FactoryInfo}, delta::FactoryInfo)
    return FactoryInfo(
        delta.id, delta.name, delta.type, delta.version, _merge_mask(previous, delta),
        _merge_properties(previous, delta, FACTORY_CHANGE_PROPERTIES),
    )
end
