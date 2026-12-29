# Uses the managed callback fixtures in current_info.jl.
@testset "Ordered object info deltas" begin
    @testset "Sparse Node updates and transient failure" begin
        props = Dict("node.name" => "science")
        params = [ParamInfo(3, 1, 99, 41)]
        node(mask; id=7, inputs=2, outputs=3, state=PipeWireAO.NODE_STATE_RUNNING,
             error=nothing, properties=props, descriptors=params) =
            NodeInfo(id, 8, 9, mask, inputs, outputs, state, error, properties, descriptors)
        queue = (
            node(NODE_CHANGE_PROPERTIES),
            node(NODE_CHANGE_INPUT_PORTS),
            node(NODE_CHANGE_OUTPUT_PORTS; inputs=0),
            node(NODE_CHANGE_STATE; state=PipeWireAO.NODE_STATE_ERROR, error="failed"),
            node(NODE_CHANGE_STATE),
            node(NODE_CHANGE_PARAMS),
            node(NODE_CHANGE_PARAMS; descriptors=[ParamInfo(3, 7, 88, 51)]),
            node(NODE_CHANGE_PARAMS; descriptors=ParamInfo[]),
            node(NODE_CHANGE_PROPERTIES; properties=Dict{String,String}()),
        )
        first = @inferred merge_info(nothing, queue[1])
        @test first.state == PipeWireAO.NODE_STATE_CREATING
        @test first.properties === props && isempty(first.params)
        @test (first.n_input_ports, first.n_output_ports) == (0, 0)
        second = @inferred merge_info(first, queue[2])
        @test (second.n_input_ports, second.n_output_ports) == (2, 0)
        @test second.change_mask == NODE_CHANGE_PROPERTIES | NODE_CHANGE_INPUT_PORTS
        @test queue[2].change_mask == NODE_CHANGE_INPUT_PORTS
        counts = merge_info(second, queue[3])
        @test (counts.n_input_ports, counts.n_output_ports) == (2, 3)
        failed = merge_info(counts, queue[4])
        running = merge_info(failed, queue[5])
        @test failed.state == PipeWireAO.NODE_STATE_ERROR && failed.error == "failed"
        @test running.state == PipeWireAO.NODE_STATE_RUNNING && running.error === nothing
        added = merge_info(running, queue[6])
        changed = merge_info(added, queue[7])
        cleared = merge_info(changed, queue[8])
        final = merge_info(cleared, queue[9])
        @test added.params === params
        @test only(changed.params) == ParamInfo(3, 7, 88, 51)
        @test isempty(cleared.params) && cleared.properties === props
        @test isempty(final.properties) && final.change_mask == 0x1f
        @test_throws ArgumentError merge_info(final, node(NODE_CHANGE_STATE; id=8))
    end

    @testset "Port and Device descriptor ownership" begin
        props = Dict("object.serial" => "101")
        params = [ParamInfo(3, 1, 99, 41)]
        for (T, descriptors, properties) in (
            (PortInfo, PORT_CHANGE_PARAMS, PORT_CHANGE_PROPERTIES),
            (DeviceInfo, DEVICE_CHANGE_PARAMS, DEVICE_CHANGE_PROPERTIES),
        )
            delta(mask, values, direction) = T === PortInfo ?
                PortInfo(8, direction, mask, props, values) : DeviceInfo(8, mask, props, values)
            initial = delta(descriptors, params, PipeWireAO.DIRECTION_OUTPUT)
            first = merge_info(nothing, initial)
            @test isempty(first.properties) && first.params === params
            next = merge_info(first, delta(properties, ParamInfo[], PipeWireAO.DIRECTION_INPUT))
            @test next.params === params && next.properties === props
            @test next.change_mask == descriptors | properties
            if T === PortInfo
                @test first.direction == PipeWireAO.DIRECTION_OUTPUT
                @test next.direction == PipeWireAO.DIRECTION_INPUT
            end
            clear = delta(descriptors, ParamInfo[], PipeWireAO.DIRECTION_INPUT)
            empty = merge_info(merge_info(next, clear), clear)
            @test isempty(empty.params) && empty.properties === props
            @test merge_info(empty, initial).params === params
        end
    end

    @testset "Client and Factory replacement" begin
        props = Dict("object.serial" => "101")
        for (T, bit) in ((ClientInfo, CLIENT_CHANGE_PROPERTIES), (FactoryInfo, FACTORY_CHANGE_PROPERTIES))
            delta(mask, values, name) = T === ClientInfo ? ClientInfo(9, mask, values) :
                FactoryInfo(9, name, "type", 3, mask, values)
            first = merge_info(nothing, delta(bit, props, "first"))
            sparse = delta(0, Dict{String,String}(), "second")
            next = merge_info(first, sparse)
            @test next.properties === props && next.change_mask == bit
            T === FactoryInfo && @test next.name == "second"
            @test isempty(merge_info(next, delta(bit, Dict{String,String}(), "second")).properties)
            # Removal drops the previous snapshot even when a new binding reuses ID 9.
            rebound = merge_info(nothing, delta(0, props, "replacement"))
            @test rebound.change_mask == 0 && isempty(rebound.properties)
        end
    end
end

@testset "Drain owned Link events after close" begin
    PW = PipeWireAO.LibPipeWire
    context = Context()
    core = CoreConnection(context; self=true)
    node = create_object(core, "adapter", Node; properties=Dict(
        "factory.name" => "support.null-audio-sink", "node.name" => "queued-link",
    ))
    link = tracker_test_object(Link, node, PW.pw_link_events)
    tracker = tracker_fixture(link, LinkInfo, PW.pw_link_events, PipeWireAO._listener_link_events)
    queue = LinkInfo[]
    format = Pod(Int32(44))
    props = Dict("link.name" => "queued")
    event(mask; output=1, pod=nothing, state=PipeWireAO.LINK_STATE_ACTIVE) =
        LinkInfo(13, output, 2, 3, 4, mask, state, nothing, pod, props)
    listener = tracker_raw_listener(tracker, (_, delta) -> begin
        push!(queue, delta)
        delta.output_node_id == 99 && close(listener)
    end)
    try
        invoke_tracker_info(tracker, event(LINK_CHANGE_FORMAT; pod=format); raw_listener=listener)
        # Reject a malformed POD before the raw listener can enqueue a partial event.
        oversized = zeros(UInt8, (1 << 20) + sizeof(PW.spa_pod))
        GC.@preserve oversized begin
            header = Ptr{PW.spa_pod}(pointer(oversized))
            unsafe_store!(header, PW.spa_pod(1 << 20, PW.SPA_TYPE_Int))
            bad = Ref(PW.pw_link_info(
                13, 1, 2, 3, 4, LINK_CHANGE_FORMAT, Int32(PipeWireAO.LINK_STATE_ACTIVE),
                C_NULL, header, C_NULL,
            ))
            invoke_tracker_native(listener, bad)
        end
        @test link.callback_error[] isa ArgumentError
        @test length(queue) == 1
        for delta in (
            event(LINK_CHANGE_PROPERTIES),
            event(LINK_CHANGE_STATE; state=PipeWireAO.LINK_STATE_ERROR),
            event(LINK_CHANGE_STATE),
            event(LINK_CHANGE_FORMAT),
            event(LINK_CHANGE_STATE; output=99),
            event(LINK_CHANGE_PROPERTIES),
        )
            invoke_tracker_info(tracker, delta; raw_listener=listener)
        end
        @test !isopen(listener)
        @test length(queue) == 6
        @test current_info(tracker).output_node_id == 1
    finally
        close(listener)
        close(tracker)
        destroy_object!(core, node)
        close(core)
        close(context)
    end
    first = @inferred merge_info(nothing, queue[1])
    @test first.state == PipeWireAO.LINK_STATE_INIT && isempty(first.properties)
    @test first.format === queue[1].format && first.format.data !== format.data
    second = @inferred merge_info(first, queue[2])
    @test second.change_mask == LINK_CHANGE_FORMAT | LINK_CHANGE_PROPERTIES
    @test second.properties == props && second.properties !== props
    failed = merge_info(second, queue[3])
    active = merge_info(failed, queue[4])
    @test failed.state == PipeWireAO.LINK_STATE_ERROR
    @test active.state == PipeWireAO.LINK_STATE_ACTIVE
    cleared = merge_info(active, queue[5])
    @test cleared.format === nothing
    @test pod_value(Int32, failed.format) == 44
    @test queue[6].output_node_id == 99 && queue[6].change_mask == LINK_CHANGE_STATE
    @test merge_info(cleared, queue[6]).output_node_id == 1
end
