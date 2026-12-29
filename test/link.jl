using PipeWireAO, Test
isdefined(@__MODULE__, :with_array_exchange_private_core) || include("private_core.jl")

@testset "Link endpoint identity" begin
    node = Global(12, 0, NODE_INTERFACE, 3, Dict("object.serial" => "9223372036854775808"))
    port = Global(14, 0, PORT_INTERFACE, 3, Dict(
        "node.id" => "12", "port.direction" => "out", "object.serial" => "9223372036854775809",
    ))
    selected = LinkEndpoint(node, port)
    @test selected.node_serial === UInt64(1) << 63
    @test selected.port_serial === selected.node_serial + UInt64(1)
    @test selected.direction == PipeWireAO.DIRECTION_OUTPUT
    @test_throws ArgumentError LinkEndpoint(port, node)
    @test_throws ArgumentError LinkEndpoint(node, node)
    for id in (UInt32(0), typemax(UInt32))
        invalid = Global(id, 0, PORT_INTERFACE, 3, port.properties)
        @test_throws ArgumentError LinkEndpoint(node, invalid)
    end

    for object in (node, port)
        original = pop!(object.properties, "object.serial")
        @test_throws ArgumentError LinkEndpoint(node, port)
        for value in ("", "0", "-1", "+1", " 42", "0x1", "18446744073709551616")
            object.properties["object.serial"] = value
            @test_throws ArgumentError LinkEndpoint(node, port)
        end
        object.properties["object.serial"] = "123"
        @test LinkEndpoint(node, port) != selected
        object.properties["object.serial"] = original
    end
    port.properties["node.id"] = "15"
    @test_throws ArgumentError LinkEndpoint(node, port)
    port.properties["node.id"] = "12"
    port.properties["port.direction"] = "input"
    @test_throws ArgumentError LinkEndpoint(node, port)
end

function link_test_selection(registry)
    ports = find_globals(registry; interface=PORT_INTERFACE)
    function select(direction)
        port = only(p for p in ports if p.properties["port.direction"] == direction)
        node = registry[parse(UInt32, port.properties["node.id"])]
        return LinkEndpoint(node, port)
    end
    return select("out"), select("in")
end

function link_test_wait(f, registry)
    timedwait(10; pollint=0.01) do
        roundtrip(registry)
        f()
    end == :ok || error("timed out waiting for private Link graph")
end

function link_test_rejections(registry, output, input)
    @test_throws ArgumentError create_link(registry, input, output)
    for name in ("link.output.node", "link.output.port", "link.input.node", "link.input.port")
        @test_throws ArgumentError create_link(
            registry, output, input; properties=(name => "0",),
        )
    end
    @test_throws ArgumentError create_link(
        registry, output, input; properties=Dict("object.linger" => "true"),
    )

    # Model each object being replaced independently, retaining its numeric ID.
    for endpoint in (output, input), id in (endpoint.node_id, endpoint.port_id)
        node, port = registry[endpoint.node_id], registry[endpoint.port_id]
        changed = id == node.id ? node : port
        changed.properties["object.serial"] = "9223372036854775809"
        stale = LinkEndpoint(node, port)
        if endpoint === output
            @test_throws ArgumentError create_link(registry, stale, input)
        else
            @test_throws ArgumentError create_link(registry, output, stale)
        end
    end
end

@testset "selected Links on a private core" begin
    with_array_exchange_private_core(; allow_passive=true) do remote
        props = Dict("remote.name" => remote)
        with_registry(; core_properties=props) do registry
            core = registry.core
            format = NdArrayFormat(NdArray.F32_LE, (2,);
                layout=NdArray.ROW_MAJOR, rate=SPA.Fraction(500, 1))
            source = sink = listener = link = nothing
            added, removed = UInt32[], UInt32[]
            try
                listener = add_listener!(registry;
                    on_global_added=(_, g) -> begin
                        g.type == LINK_INTERFACE && push!(added, g.id)
                        nothing
                    end,
                    on_global_removed=(_, id) -> (push!(removed, id); nothing),
                )
                sink = NdArraySink(core, "link.sink", zeros(Float32, 2), format)
                source = NdArraySource(core, "link.source", zeros(Float32, 2), format)
                link_test_wait(registry) do
                    length(find_globals(registry; interface=PORT_INTERFACE)) == 2
                end
                output, input = link_test_selection(registry)
                link_test_rejections(registry, output, input)
                roundtrip(registry)
                @test isempty(added)

                # Replace the source before the caller submits its original selection.
                close(source)
                link_test_wait(registry) do
                    find_global(registry, output.node_id) === nothing
                end
                @test_throws ArgumentError create_link(registry, output, input)
                source = NdArraySource(core, "link.successor", zeros(Float32, 2), format)
                link_test_wait(registry) do
                    length(find_globals(registry; interface=PORT_INTERFACE)) == 2
                end
                successor, unchanged = link_test_selection(registry)
                @test unchanged == input
                @test successor.node_id == output.node_id
                @test successor.port_id == output.port_id
                @test successor.node_serial != output.node_serial
                @test successor.port_serial != output.port_serial
                @test_throws ArgumentError create_link(registry, output, input)
                roundtrip(registry)
                @test isempty(added)
                @test isempty(find_globals(registry; interface=LINK_INTERFACE))

                # The generic factory still accepts those same IDs after replacement.
                ids = Dict(
                    "link.output.node" => string(output.node_id),
                    "link.output.port" => string(output.port_id),
                    "link.input.node" => string(input.node_id),
                    "link.input.port" => string(input.port_id),
                )
                link = create_object(core, LINK_FACTORY, Link; properties=ids)
                roundtrip(registry)
                @test only(added) == bound_id(link)
                empty!(removed)
                close(link)
                roundtrip(registry)
                @test only(added) in removed

                for passive in (false, true)
                    infos = LinkInfo[]
                    bound = UInt32[]
                    extras = Dict("object.path" => "test/selected", "link.passive" => string(passive))
                    link = create_link(registry, successor, input; properties=extras,
                        on_bound=(_, id) -> (push!(bound, id); nothing),
                        on_info=(_, info) -> (push!(infos, info); nothing),
                    )
                    link_test_wait(registry) do
                        any(info -> info.state == PipeWireAO.LINK_STATE_PAUSED, infos)
                    end
                    @test only(bound) == bound_id(link) == last(added)
                    initial = first(infos)
                    @test all(pair -> pair in initial.properties, ids)
                    @test initial.properties["object.path"] == "test/selected"
                    @test initial.properties["object.linger"] == "false"
                    @test get(initial.properties, "link.passive", "false") == string(passive)
                    @test !haskey(extras, "object.linger")
                    if passive
                        errors = PipeWireError[]
                        duplicate = create_link(registry, successor, input;
                            on_error=(_, _, err) -> (push!(errors, err); nothing))
                        try
                            @test_throws PipeWireError roundtrip(registry)
                            @test only(errors).code == -Base.Libc.EEXIST
                        finally
                            close(duplicate)
                        end
                    end
                    empty!(removed)
                    close(link)
                    roundtrip(registry)
                    @test only(bound) in removed
                    @test isempty(find_globals(registry; interface=LINK_INTERFACE))
                end
                @test length(added) == 3
                stop_global_tracking!(registry)
                @test_throws InvalidStateException create_link(registry, successor, input)
            finally
                link === nothing || close(link)
                listener === nothing || close(listener)
                source === nothing || close(source)
                sink === nothing || close(sink)
            end
        end
    end
end

@testset "ThreadLoop Link follows endpoint disconnect" begin
    with_array_exchange_private_core() do remote
        props = Dict("remote.name" => remote)
        loop = ThreadLoop("test.selected.link")
        try
            with_registry(; loop, core_properties=props) do registry
                start!(loop)
                link = nothing
                removed = Threads.Atomic{Bool}(false)
                try
                    with_registry(; core_properties=props) do owner
                        format = NdArrayFormat(NdArray.F32_LE, (2,);
                            layout=NdArray.ROW_MAJOR, rate=SPA.Fraction(500, 1))
                        source = sink = nothing
                        try
                            source = NdArraySource(owner.core, "link.out", zeros(Float32, 2), format)
                            sink = NdArraySink(owner.core, "link.in", zeros(Float32, 2), format)
                            link_test_wait(owner) do
                                length(find_globals(owner; interface=PORT_INTERFACE)) == 2
                            end
                            roundtrip(registry)
                            output, input = link_test_selection(registry)
                            # The helper acquires the running loop's lock itself.
                            link = create_link(registry, output, input;
                                on_removed=_ -> (removed[] = true; nothing))
                            roundtrip(registry)
                            roundtrip(owner)
                            @test only(find_globals(owner; interface=LINK_INTERFACE)).id ==
                                bound_id(link)
                        finally
                            source === nothing || close(source)
                            sink === nothing || close(sink)
                        end
                    end
                    link_test_wait(registry) do
                        removed[] && isempty(find_globals(registry; interface=LINK_INTERFACE)) &&
                            isempty(find_globals(registry; interface=PORT_INTERFACE))
                    end
                    @test removed[]
                    @test isempty(find_globals(registry; interface=PORT_INTERFACE))
                finally
                    stop!(loop)
                    link === nothing || close(link)
                end
            end
        finally
            close(loop)
        end
    end
end
