# Run against the native CPU test double only, never a hardware driver.
using Test, PipeWireAO, Libdl

@testset "Device pool ownership" begin
    library = dlopen(PipeWireAO.LibPipeWire.libpipewire_ao)
    dlsym(library, :test_flushes)
    @test_throws ArgumentError RDMAPool([16])
    @test_throws PipeWireError RDMAPool([16, 0])
    wide = UInt64(1) << 32
    large = RDMAPool([wide + 64, wide + 32])
    try
        @test sizeof(eltype(large.ports)) == 40
        io = Base.fdio(export_dmabuf(large, 1), true)
        try
            @test stat(io).size >= wide + 64
        finally
            close(io)
        end
    finally
        close(large)
    end
    pool = RDMAPool([16, 32])
    try
        @test isopen(pool)
        @test_throws BoundsError export_dmabuf(pool, 0)
        first_fd = export_dmabuf(pool, 1)
        second_fd = export_dmabuf(pool, 1)
        try
            @test first_fd != second_fd
        finally
            close(Base.fdio(first_fd, true))
            close(Base.fdio(second_fd, true))
        end
        buffers = (FilterBuffer(),)
        @test_throws InvalidStateException with_rdma_frame(
            error, pool, buffers, buffers, (8, 8), (4, 4); peer_complete=true)
    finally
        close(pool)
        dlclose(library)
    end
    @test !isopen(pool)
    @test isnothing(close(pool))
    @test_throws PipeWireError export_dmabuf(pool, 1)
end

function loan_buffer(fd, size)
    native = PipeWireAO.LibPipeWire
    chunk = [native.spa_chunk(0, size, 1, 0, 0)]
    data = [native.spa_data(native.SPA_DATA_DmaBuf, SPA.DATA_FLAG_READWRITE,
        reinterpret(Cint, fd), 0, 16, C_NULL, pointer(chunk))]
    spa = [native.spa_buffer(0, 1, C_NULL, pointer(data))]
    packet = [native.pw_buffer(pointer(spa), C_NULL, 0, 0, 0)]
    return (; chunk, data, spa, packet, buffer=FilterBuffer(pointer(packet), C_NULL))
end

@testset "Scoped submission and publication" begin
    pool = RDMAPool([16, 16])
    files = IOStream[]
    try
        for i in 1:2
            push!(files, Base.fdio(export_dmabuf(pool, i), true))
        end
        input = loan_buffer(fd(files[1]), 8)
        output = loan_buffer(fd(files[2]), 0)
        GC.@preserve input output begin
            frame(f) = with_rdma_frame(f, pool, (input.buffer,), (output.buffer,),
                (8, 8), (4, 4); peer_complete=true)
            @test_throws ErrorException frame((args...) -> error("submission failed"))
            @test iszero(only(output.chunk).size)
            @test !frame((args...) -> false)
            @test iszero(only(output.chunk).size)
            published = frame() do stream, sources, targets
                @test_throws InvalidStateException close(pool)
                @test_throws InvalidStateException frame(error)
                PipeWireAO.unsafe_rdma_copy!(stream, only(targets), only(sources), 8)
                return true
            end
            @test published
            @test only(output.chunk).size == 8
        end
    finally
        foreach(close, files)
        close(pool)
    end
end

@testset "Device callback requires a completion stream" begin
    format = NdArrayFormat(NdArray.U8, (8,); layout=NdArray.COLUMN_MAJOR,
        rate=SPA.Fraction(UInt32(1000), UInt32(1)))
    schema = "org.pipewireao.test.vector/1"
    ports = (NdArrayFilterPort("input", PipeWireAO.DIRECTION_INPUT, format; schema),
        NdArrayFilterPort("output", PipeWireAO.DIRECTION_OUTPUT, format; schema))
    observed = Ref(UInt64(0))
    filter = NdArrayFilter("test.device", ports;
        on_process=(stream, inputs, outputs) -> (observed[] = stream))
    try
        callback = PipeWireAO._device_process_pointer(typeof(filter))
        function invoke_device(stream)
            return ccall(callback, Cint, (Ptr{Cvoid}, UInt64, Ptr{Cvoid}, UInt32,
                Ptr{Cvoid}, UInt32), pointer_from_objref(filter), stream, C_NULL, 0, C_NULL, 0)
        end
        GC.@preserve filter begin
            @test invoke_device(7) == 0
            @test observed[] == 7
            @test invoke_device(0) < 0
            @test observed[] == 7
            @test filter.callback_error[] isa ArgumentError
        end
    finally
        close(filter)
    end
end
