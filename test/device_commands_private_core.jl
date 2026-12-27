using Test, PipeWireAO
isdefined(@__MODULE__, :with_array_exchange_private_core) || include("private_core.jl")

@testset "device commands on a private software device" begin
    with_array_exchange_private_core(; device_module_dir=ENV["PIPEWIREAO_TEST_DEVICE_DIR"]) do remote
        loop = ThreadLoop("test.device.commands")
        context, core, registry = with_thread_loop_lock(loop) do _
            context = Context(loop)
            core = CoreConnection(context; properties=Dict("remote.name" => remote))
            context, core, Registry(core)
        end
        start!(loop)
        device = older = nothing
        receipt = Ref("")
        try
            roundtrip(core)
            target = only(find_globals(registry; properties=("device.name" => "test.binding.device",)))
            # SPA_DEVICE_COMMAND_User carries an application-defined payload.
            command = device_command(0, (SPA.Property(SPA.PROP_DEVICE, "julia"),))
            with_thread_loop_lock(loop) do _
                device = bind(registry, target, Device;
                    on_info=(_, info) -> begin
                        receipt[] = get(info.properties, "test.receipt", "")
                        nothing
                    end)
                older = bind(registry, target, Device; version=3)
                @test device.proxy.version == 4
                @test_throws ArgumentError send_command!(older, command)
                @test_throws ArgumentError send_command!(device, node_command(0))
                @test send_command!(device, command) === device
            end
            roundtrip(core)
            @test receipt[] == "julia"
        finally
            with_thread_loop_lock(loop) do _
                for resource in (older, device, registry, core, context)
                    resource === nothing || close(resource)
                end
            end
            close(loop)
        end
        if haskey(ENV, "PIPEWIREAO_TEST_RUST_REGISTRY")
            tests = ENV["PIPEWIREAO_TEST_RUST_REGISTRY"]
            run(addenv(`$tests --ignored --skip enumeration_sequences`, "PIPEWIREAO_TEST_REMOTE" => remote))
        end
    end
end
