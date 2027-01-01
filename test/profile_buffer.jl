@testset "Optional node timing on a stream" begin
    if PipeWireAO.supports_node_timing()
        context = Context()
        core = CoreConnection(context; self=true)
        stream = Stream(core, "timing-test")
        attach! = PipeWireAO.set_profile_buffer!
        try
            buffer = zeros(UInt64, 1044 + 5 * 16_384)
            buffer[1] = 1
            buffer[3] = 500_000
            @test attach!(stream, buffer) === stream
            @test stream.profile_buffer === buffer
            if PipeWireAO.supports_latency_monitor()
                latency = zeros(UInt64, 298)
                latency[1] = 4
                latency[3] = 500_000
                @test PipeWireAO.set_latency_buffer!(stream, latency) === stream
                @test_throws SystemError PipeWireAO.set_latency_buffer!(stream, buffer)
                @test_throws SystemError attach!(stream, latency)
                @test stream.latency_buffer === latency
                @test PipeWireAO.set_latency_buffer!(stream, nothing) === stream
                @test isnothing(stream.latency_buffer)
                @test stream.profile_buffer === buffer
            end
            @test_throws SystemError attach!(stream, zeros(UInt64, 3))
            @test stream.profile_buffer === buffer
            @test attach!(stream, nothing) === stream
            @test stream.profile_buffer === nothing
            @test attach!(stream, buffer) === stream
        finally
            close(stream)
            close(core)
            close(context)
        end
        @test_throws InvalidStateException attach!(stream, nothing)
    else
        @test_skip "The loaded SDK predates node timing"
    end
end

@testset "Optional stage timing on an ndarray filter" begin
    if PipeWireAO.supports_node_timing()
        format = NdArrayFormat(NdArray.U8, (1,); layout=NdArray.COLUMN_MAJOR)
        ports = (
            NdArrayFilterPort("input", PipeWireAO.DIRECTION_INPUT, format),
            NdArrayFilterPort("output", PipeWireAO.DIRECTION_OUTPUT, format),
        )
        filter = NdArrayFilter("timing-test", ports; on_process=Returns(nothing))
        attach! = PipeWireAO.set_profile_buffer!
        try
            # SPA_PROFILER_STAGE_WORDS includes two activation timestamps.
            buffer = zeros(UInt64, 1044 + 5 * 16_384 + 2)
            buffer[1] = 3 # SPA_PROFILER_TIMING_JULIA
            buffer[3] = 1
            @test attach!(filter, buffer) === filter
            @test filter.profile_buffer === buffer
            @test_throws SystemError attach!(filter, zeros(UInt64, 3))
            @test filter.profile_buffer === buffer
            @test attach!(filter, nothing) === filter
            @test isnothing(filter.profile_buffer)
        finally
            close(filter)
        end
        @test_throws InvalidStateException attach!(filter, nothing)
    else
        @test_skip "The loaded SDK predates node timing"
    end
end
