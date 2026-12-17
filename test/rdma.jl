# Run against the native CPU test double only, never a hardware driver.
using Test, PipeWireAO, Libdl

@testset "Device pool ownership" begin
    library = dlopen(PipeWireAO.LibPipeWire.libpipewire_ao)
    dlsym(library, :test_flushes)
    @test_throws ArgumentError RDMAPool([16])
    @test_throws PipeWireError RDMAPool([16, 0])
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
