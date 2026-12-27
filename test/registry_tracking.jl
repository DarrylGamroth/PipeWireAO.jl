using Test, PipeWireAO
isdefined(@__MODULE__, :with_array_exchange_private_core) || include("private_core.jl")

@testset "stop global tracking preserves independently bound proxies" begin
    with_array_exchange_private_core() do remote
        loop = ThreadLoop("test.registry.tracking")
        context, core, registry = with_thread_loop_lock(loop) do _
            context = Context(loop)
            core = CoreConnection(context; properties=Dict("remote.name" => remote))
            context, core, Registry(core)
        end
        start!(loop)
        filter = node = listener = late = nothing
        core_events = proxy_events = nothing
        bindings = Dict{UInt32,UInt32}()
        core_names = Dict{Tuple{UInt32,UInt32},String}()
        proxy_names = Dict{UInt32,String}()
        infos = NodeInfo[]
        removed = Ref(false)
        additions = Ref(0)
        try
            filter = with_thread_loop_lock(loop) do _
                value = Filter(core, "test.registry.retained";
                    properties=Dict("node.name" => "test.registry.retained"))
                connect!(value; flags=FILTER_INACTIVE | FILTER_ASYNC)
                value
            end
            @test timedwait(5; pollint=0.01) do
                roundtrip(core)
                !isempty(find_globals(registry; properties=("node.name" => "test.registry.retained",)))
            end == :ok
            for (name, interface) in (
                (CLIENT_NODE_FACTORY, CLIENT_NODE_INTERFACE),
                (LINK_FACTORY, LINK_INTERFACE),
                (SPA_NODE_FACTORY, NODE_INTERFACE),
            )
                factory = only(find_globals(registry; properties=("factory.name" => name,)))
                @test factory.type == FACTORY_INTERFACE
                @test factory.properties["factory.type.name"] == interface
            end
            @test PipeWireAO.LibPipeWire.PW_VERSION_DEVICE == 4
            for (type, offered, expected) in (
                (Node, 2, 2), (Node, 4, 3), (Device, 3, 3), (Device, 4, 4), (Device, 5, 4),
            )
                spec = PipeWireAO._interface_spec(type)
                @test min(offered, spec.version) == expected
                item = PipeWireAO.Global(0, 0, spec.name, offered, Dict{String,String}())
                @test_throws ArgumentError bind(registry, item, type; version=expected + 1)
            end
            global_object = only(find_globals(registry; properties=("node.name" => "test.registry.retained",)))
            with_thread_loop_lock(loop) do _
                core_events = add_listener!(core;
                    on_bound_id=(_, id, global_id) -> (bindings[id] = global_id; nothing),
                    on_bound_properties=(_, id, global_id, props) -> begin
                        core_names[(id, global_id)] = get(props, "node.name", "")
                        nothing
                    end)
                node = bind(registry, global_object, Node;
                    on_info=(node, info) -> (push!(infos, info); nothing),
                    on_removed=node -> (removed[] = true; nothing))
                proxy_events = add_listener!(node.proxy;
                    on_bound_properties=(_, global_id, props) -> begin
                        proxy_names[global_id] = get(props, "node.name", "")
                        nothing
                    end)
                listener = add_listener!(registry;
                    on_global_added=(registry, global_object) -> (additions[] += 1; nothing))
            end
            roundtrip(core)
            @test !isempty(infos)
            @test bindings[proxy_id(node)] == bound_id(node) == global_object.id
            @test core_names[(proxy_id(node), global_object.id)] == "test.registry.retained"
            @test proxy_names[global_object.id] == "test.registry.retained"
            snapshot = globals(registry)
            @test stop_global_tracking!(registry) === registry
            @test stop_global_tracking!(registry) === registry
            @test isopen(registry) && isopen(node)
            @test_throws InvalidStateException close(registry)
            count_before = additions[]
            with_thread_loop_lock(loop) do _
                late = Filter(core, "test.registry.late";
                    properties=Dict("node.name" => "test.registry.late"))
                connect!(late; flags=FILTER_INACTIVE | FILTER_ASYNC)
                update_properties!(filter, Dict("test.proof" => "changed"))
            end
            @test timedwait(5; pollint=0.01) do
                roundtrip(core)
                additions[] > count_before && any(info ->
                    get(info.properties, "test.proof", nothing) == "changed", infos)
            end == :ok
            @test isempty(find_globals(registry; properties=("node.name" => "test.registry.late",)))
            @test map(object -> object.id, globals(registry)) == map(object -> object.id, snapshot)
            with_thread_loop_lock(loop) do _
                close(listener)
            end
            listener = nothing
            with_thread_loop_lock(loop) do _
                close(filter)
            end
            filter = nothing
            @test timedwait(5; pollint=0.01) do
                roundtrip(core)
                removed[]
            end == :ok
            @test isopen(registry)
        finally
            with_thread_loop_lock(loop) do _
                for resource in (listener, proxy_events, core_events, node, late, filter, registry, core, context)
                    resource === nothing || close(resource)
                end
            end
            close(loop)
        end
        @test_throws InvalidStateException stop_global_tracking!(registry)
    end
end
