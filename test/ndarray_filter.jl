include("native_sdk.jl")
using PipeWireAO
using Test

const NativeNdArrayFilterBuffer = PipeWireAO.LibPipeWire.pw_ndarray_filter_buffer

function ndarray_filter_test_process(
    ::Ptr{Cvoid},
    ::Ptr{PipeWireAO.LibPipeWire.pw_ndarray_filter_buffer},
    ::UInt32,
    ::Ptr{PipeWireAO.LibPipeWire.pw_ndarray_filter_buffer},
    ::UInt32,
)::Cint
    return Cint(0)
end

struct NdArrayFilterPrepareRecorder
    count::Base.RefValue{Int}
end

function (callback::NdArrayFilterPrepareRecorder)(::NdArrayFilter)
    callback.count[] += 1
    return nothing
end

struct NdArrayFilterProcessRecorder
    count::Base.RefValue{Int}
end

function (callback::NdArrayFilterProcessRecorder)(
    ::NdArrayFilter,
    inputs::NdArrayFilterBuffers{false},
    outputs::NdArrayFilterBuffers{true},
)
    input = inputs[1]
    output = outputs[1]
    input_bytes = bytes(input)
    output_bytes = bytes(output)
    @inbounds for index in eachindex(input_bytes, output_bytes)
        output_bytes[index] = input_bytes[index]
    end
    propagate_metadata!(output, input)
    callback.count[] += 1
    return nothing
end

struct NdArrayFilterDeactivateRecorder
    count::Base.RefValue{Int}
end

function (callback::NdArrayFilterDeactivateRecorder)(::NdArrayFilter)
    callback.count[] += 1
    return nothing
end

struct NativeNdArrayBufferFixture <: AbstractVector{NativeNdArrayFilterBuffer}
    buffers::Vector{NativeNdArrayFilterBuffer}
    records::MetadataSnapshot
    payload::Vector{UInt8}
end
Base.size(fixture::NativeNdArrayBufferFixture) = size(fixture.buffers)
Base.getindex(fixture::NativeNdArrayBufferFixture, index::Int) = fixture.buffers[index]
Base.pointer(fixture::NativeNdArrayBufferFixture) = pointer(fixture.buffers)
Base.IndexStyle(::Type{NativeNdArrayBufferFixture}) = IndexLinear()

function native_ndarray_filter_buffer(
    data::Vector{UInt8};
    flags=UInt32(0),
    present::Bool=true,
    available=UInt32(0),
    valid=UInt32(0),
    sequence=UInt64(0),
)
    native = PipeWireAO.LibPipeWire
    snapshot = MetadataSnapshot((MetadataRequirement(SPA.META_HEADER),))
    header = available != 0 || valid != 0
    header && set_buffer_header!(writable_metadata_records(snapshot),BufferHeader(0,0,10,0,sequence))
    storage = [native.pw_ndarray_filter_buffer(
        UInt32(sizeof(native.pw_ndarray_filter_buffer)), flags,
        present ? Ptr{Cvoid}(pointer(data)) : C_NULL,
        present ? UInt32(length(data)) : UInt32(0),
        present ? UInt32(length(data)) : UInt32(0), header ? UInt32(1) : UInt32(0), UInt32(0),
        header ? pointer(snapshot.descriptors) : C_NULL,
    )]
    return NativeNdArrayBufferFixture(storage, snapshot, data)
end

function invoke_ndarray_filter_prepare(events, filter::T) where {T<:NdArrayFilter}
    return ccall(events.prepare_process_thread, Cint, (Ref{T},), filter)
end

function invoke_ndarray_filter_apply_props(events, filter::T) where {T<:NdArrayFilter}
    return ccall(events.apply_props, Cint, (Ref{T},), filter)
end

function invoke_ndarray_filter_process(
    events,
    filter::NdArrayFilter,
    inputs::AbstractVector{NativeNdArrayFilterBuffer},
    outputs::AbstractVector{NativeNdArrayFilterBuffer},
)
    return GC.@preserve filter inputs outputs ccall(
        events.process,
        Cint,
        (
            Ptr{Cvoid},
            Ptr{NativeNdArrayFilterBuffer},
            UInt32,
            Ptr{NativeNdArrayFilterBuffer},
            UInt32,
        ),
        pointer_from_objref(filter),
        pointer(inputs),
        UInt32(length(inputs)),
        pointer(outputs),
        UInt32(length(outputs)),
    )
end

# A function barrier excludes boxing borrowed fixture owners at global test scope.
ndarray_filter_process_allocations(events, filter, inputs, outputs) =
    @allocated invoke_ndarray_filter_process(events, filter, inputs, outputs)

function ndarray_filter_process_sample(events, filter, inputs, outputs)
    return @timed invoke_ndarray_filter_process(events, filter, inputs, outputs)
end

function invoke_ndarray_filter_deactivate(events, filter::T) where {T<:NdArrayFilter}
    return ccall(events.deactivate, Cint, (Ref{T},), filter)
end

function invoke_ndarray_filter_parameter(
    events,
    filter::T,
    input_port::UInt32,
    parameter::AbstractVector{NativeNdArrayFilterBuffer},
) where {T<:NdArrayFilter}
    return GC.@preserve parameter ccall(
        events.update_parameter,
        Cint,
        (Ref{T}, UInt32, Ptr{NativeNdArrayFilterBuffer}),
        filter,
        input_port,
        pointer(parameter),
    )
end

function invoke_ndarray_filter_prop_info(events, filter::T, index::UInt32) where {T<:NdArrayFilter}
    result = Ref{Ptr{PipeWireAO.LibPipeWire.spa_pod}}(C_NULL)
    status = ccall(
        events.enum_prop_info,
        Cint,
        (Ref{T}, UInt32, Ref{Ptr{PipeWireAO.LibPipeWire.spa_pod}}),
        filter,
        index,
        result,
    )
    return status, result[]
end

function invoke_ndarray_filter_get_props(events, filter::T) where {T<:NdArrayFilter}
    result = Ref{Ptr{PipeWireAO.LibPipeWire.spa_pod}}(C_NULL)
    status = ccall(
        events.get_props,
        Cint,
        (Ref{T}, Ref{Ptr{PipeWireAO.LibPipeWire.spa_pod}}),
        filter,
        result,
    )
    return status, result[]
end


function invoke_ndarray_filter_set_props(events, filter::T, properties::Pod) where {T<:NdArrayFilter}
    return ccall(
        events.set_props,
        Cint,
        (Ref{T}, Ptr{PipeWireAO.LibPipeWire.spa_pod}),
        filter,
        PipeWireAO._pod_pointer(properties),
    )
end


function invoke_ndarray_filter_reset(events, filter::T) where {T<:NdArrayFilter}
    return ccall(events.reset, Cint, (Ref{T},), filter)
end

mutable struct ForeignNdArrayFilterInvocation{T<:NdArrayFilter}
    events::PipeWireAO.LibPipeWire.pw_ndarray_filter_events
    filter::T
    inputs::NativeNdArrayBufferFixture
    outputs::NativeNdArrayBufferFixture
    result::Cint
end

function invoke_ndarray_filter_process_foreign(
    invocation::ForeignNdArrayFilterInvocation,
)::Cvoid
    try
        invocation.result = invoke_ndarray_filter_process(
            invocation.events,
            invocation.filter,
            invocation.inputs,
            invocation.outputs,
        )
    catch
        invocation.result = Cint(-Base.Libc.EFAULT)
    end
    return nothing
end

function invoke_ndarray_filter_process_on_foreign_thread(
    events,
    filter::T,
    inputs,
    outputs,
) where {T<:NdArrayFilter}
    invocation = ForeignNdArrayFilterInvocation(
        events,
        filter,
        inputs,
        outputs,
        Cint(-Base.Libc.EINPROGRESS),
    )
    thread = Ref{UInt}(0)
    worker = @cfunction(
        invoke_ndarray_filter_process_foreign,
        Cvoid,
        (Ref{ForeignNdArrayFilterInvocation{T}},),
    )
    GC.@preserve invocation begin
        @test ccall(
            :uv_thread_create,
            Cint,
            (Ref{UInt}, Ptr{Cvoid}, Ref{ForeignNdArrayFilterInvocation{T}}),
            thread,
            worker,
            invocation,
        ) == 0
        @test ccall(:uv_thread_join, Cint, (Ref{UInt},), thread) == 0
    end
    return invocation.result
end

struct NdArrayFilterThreadRecorder
    pool::Base.RefValue{Symbol}
end

struct NdArrayFilterParameterRecorder
    count::Base.RefValue{Int}
    input_port::Base.RefValue{Int}
    value::Base.RefValue{UInt8}
end

function (callback::NdArrayFilterParameterRecorder)(
    ::NdArrayFilter,
    input_port::Int,
    parameter::NdArrayFilterBuffer{false},
)
    callback.count[] += 1
    callback.input_port[] = input_port
    callback.value[] = bytes(parameter)[1]
    return callback.count[] > 1
end

function (callback::NdArrayFilterThreadRecorder)(
    ::NdArrayFilter,
    inputs::NdArrayFilterBuffers{false},
    outputs::NdArrayFilterBuffers{true},
)
    callback.pool[] = Threads.threadpool()
    copyto!(bytes(outputs[1]), bytes(inputs[1]))
    return nothing
end

const NDARRAY_FILTER_TEST_PROCESS = @cfunction(
    ndarray_filter_test_process,
    Cint,
    (
        Ptr{Cvoid},
        Ptr{PipeWireAO.LibPipeWire.pw_ndarray_filter_buffer},
        UInt32,
        Ptr{PipeWireAO.LibPipeWire.pw_ndarray_filter_buffer},
        UInt32,
    ),
)

@testset "native ndarray bindings remain private" begin
    @test !Base.isexported(PipeWireAO, :LibPipeWire)
    @test !Base.isexported(PipeWireAO, :pw_ndarray_filter)
    @test !Base.isexported(PipeWireAO, :pw_ndarray_filter_config)
    @test !Base.isexported(PipeWireAO, :pw_ndarray_filter_new)
end

@testset "generated ndarray filter ABI" begin
    native = PipeWireAO.LibPipeWire

    @test sizeof(native.pw_ndarray_filter_buffer) == 40
    @test :acquisition ∉ fieldnames(native.pw_ndarray_filter_buffer)
    @test fieldtype(native.pw_ndarray_filter_buffer, :metas) === Ptr{native.spa_meta}
    @test sizeof(native.pw_ndarray_filter_format) == 40
    @test sizeof(native.pw_ndarray_filter_port) == 80
    @test :profile ∉ fieldnames(native.pw_ndarray_filter_format)
    @test sizeof(native.pw_ndarray_filter_events) == 80
    @test sizeof(native.pw_ndarray_filter_config) == 56
    @test native.PW_NDARRAY_FILTER_FLAG_NONE == UInt32(0)
    @test native.PW_NDARRAY_FILTER_FLAG_RT_PROCESS == UInt32(1)
    @test native.PW_NDARRAY_FILTER_FLAG_INDEPENDENT_INPUTS == UInt32(2)
    @test native.PW_NDARRAY_FILTER_FLAG_OWNER_RUN_CONTROL == UInt32(4)
    @test native.PW_NDARRAY_FILTER_FLAG_OWNER_PROPERTIES == UInt32(8)
    @test native.PW_NDARRAY_FILTER_FLAG_OWNER_RESET_CONTROL == UInt32(16)
    @test native.PW_NDARRAY_FILTER_FLAG_FIFO_INPUTS == UInt32(32)
    @test native.PW_NDARRAY_FILTER_PORT_FLAG_NONE == UInt32(0)
    @test native.PW_NDARRAY_FILTER_PORT_FLAG_PARAMETER == UInt32(1)
    @test native.PW_NDARRAY_FILTER_BUFFER_FLAG_NONE == UInt32(0)
    @test native.PW_NDARRAY_FILTER_BUFFER_FLAG_OUTPUT_UNAVAILABLE == UInt32(1)
    @test native.PW_NDARRAY_FILTER_BUFFER_FLAG_INPUT_UNAVAILABLE == UInt32(2)

    shape = UInt32[8]
    names = ["input"]
    schemas = ["org.pipewireao.test.ndarray/1"]
    events = [
        native.pw_ndarray_filter_events(
            UInt32(5),
            C_NULL,
            NDARRAY_FILTER_TEST_PROCESS,
            C_NULL,
            C_NULL,
            C_NULL,
            C_NULL,
            C_NULL,
            C_NULL,
            C_NULL,
        ),
    ]
    ports = Vector{native.pw_ndarray_filter_port}(undef, 1)
    GC.@preserve shape names schemas begin
        ports[1] = native.pw_ndarray_filter_port(
            UInt32(sizeof(native.pw_ndarray_filter_port)),
            UInt32(0),
            native.SPA_DIRECTION_INPUT,
            UInt32(0),
            pointer(names[1]),
            native.pw_ndarray_filter_format(
                native.SPA_ELEMENT_TYPE_F32_LE,
                native.SPA_NDARRAY_LAYOUT_COLUMN_MAJOR,
                UInt32(0),
                UInt32(0),
                UInt32(1),
                pointer(shape),
                pointer(schemas[1]),
            ),
            UInt32(0),UInt32(0),C_NULL,
        )
    end

    result = Ref{Ptr{native.pw_ndarray_filter}}(C_NULL)
    node_name = "test.generated.ndarray.filter"
    GC.@preserve shape names schemas events ports node_name begin
        config = native.pw_ndarray_filter_config(
            UInt32(sizeof(native.pw_ndarray_filter_config)),
            UInt32(0),
            pointer(node_name),
            C_NULL,
            UInt32(1),
            UInt32(0),
            pointer(ports),
            pointer(events),
            C_NULL,
        )
        current_events = events[1]
        for old_version in UInt32(0):UInt32(4)
            events[1] = native.pw_ndarray_filter_events(old_version,
                ntuple(index -> getfield(current_events, index + 1), 9)...)
            @test native.pw_ndarray_filter_new(Ref(config), result) == -Base.Libc.EINVAL
            @test result[] == C_NULL
        end
        events[1] = current_events
        @test native.pw_ndarray_filter_new(Ref(config), result) == 0
    end
    @test result[] != C_NULL
    @test native.pw_ndarray_filter_get_state(result[]) ==
          native.PW_FILTER_STATE_UNCONNECTED
    @test native.pw_ndarray_filter_get_error(result[]) == 0
    @test native.pw_ndarray_filter_get_node_id(result[]) == typemax(UInt32)
    native.pw_ndarray_filter_destroy(result[])
end

@testset "ndarray Parameter Port callback" begin
    native = PipeWireAO.LibPipeWire
    format = NdArrayFormat(NdArray.U8, (1,); layout=NdArray.COLUMN_MAJOR)
    repeated_format = NdArrayFormat(
        NdArray.U8,
        (1,);
        layout=NdArray.COLUMN_MAJOR,
        rate=SPA.Fraction(UInt32(1), UInt32(1)),
    )
    @test_throws ArgumentError NdArrayFilterPort(
        "parameter",
        PipeWireAO.DIRECTION_OUTPUT,
        format;
        parameter=true,
    )
    @test_throws ArgumentError NdArrayFilterPort(
        "parameter",
        PipeWireAO.DIRECTION_INPUT,
        repeated_format;
        parameter=true,
    )
    parameter_port = NdArrayFilterPort(
        "parameter",
        PipeWireAO.DIRECTION_INPUT,
        format;
        parameter=true,
    )
    @test parameter_port.parameter
    @test_throws ArgumentError NdArrayFilter(
        "test.ndarray.parameter.missing-callback",
        (parameter_port,);
        on_process=(filter, inputs, outputs) -> nothing,
    )

    recorder = NdArrayFilterParameterRecorder(Ref(0), Ref(0), Ref(UInt8(0)))
    filter = NdArrayFilter(
        "test.ndarray.parameter",
        (parameter_port,);
        on_process=(filter, inputs, outputs) -> nothing,
        on_parameter=recorder,
    )
    events = PipeWireAO._ndarray_filter_events(filter)
    storage = PipeWireAO._native_ndarray_filter_ports(NdArrayFilterPort[parameter_port])
    @test events.version == UInt32(5)
    @test events.update_parameter != C_NULL
    @test only(storage.native).flags == native.PW_NDARRAY_FILTER_PORT_FLAG_PARAMETER

    parameter_data = UInt8[23]
    parameter = native_ndarray_filter_buffer(parameter_data)
    GC.@preserve parameter_data parameter begin
        @test invoke_ndarray_filter_parameter(events, filter, UInt32(0), parameter) ==
              -Base.Libc.EBUSY
        @test invoke_ndarray_filter_parameter(events, filter, UInt32(0), parameter) == 0
    end
    @test recorder.count[] == 2
    @test recorder.input_port[] == 1
    @test recorder.value[] == 23
    close(filter)

    invalid_filter = NdArrayFilter(
        "test.ndarray.parameter.invalid-result",
        (parameter_port,);
        on_process=(filter, inputs, outputs) -> nothing,
        on_parameter=(filter, input_port, parameter) -> nothing,
    )
    invalid_events = PipeWireAO._ndarray_filter_events(invalid_filter)
    GC.@preserve parameter_data parameter begin
        @test invoke_ndarray_filter_parameter(
            invalid_events,
            invalid_filter,
            UInt32(0),
            parameter,
        ) == -Base.Libc.EFAULT
    end
    @test invalid_filter.callback_error[] isa ArgumentError
    close(invalid_filter)
end

@testset "ndarray callback metadata and conditional output" begin
    native = PipeWireAO.LibPipeWire
    metadata = UInt32(1)
    input_data = UInt8[1]
    output_data = UInt8[0]
    input = native_ndarray_filter_buffer(
        input_data;
        available=metadata,
        valid=metadata,
        sequence=29,
    )
    output = native_ndarray_filter_buffer(output_data; available=metadata)
    GC.@preserve input_data output_data input output begin
        inputs = NdArrayFilterBuffers{false}(Ptr{Cvoid}(pointer(input)), UInt32(1))
        outputs = NdArrayFilterBuffers{true}(Ptr{Cvoid}(pointer(output)), UInt32(1))
        input_buffer = inputs[1]
        output_buffer = outputs[1]

        @test input_available(input_buffer)
        @test buffer_header(input_buffer) == BufferHeader(UInt32(0), UInt32(0), 10, 0, 29)
        @test buffer_header(output_buffer) == BufferHeader(0,0,10,0,0)
        replacement = BufferHeader(UInt32(3), UInt32(0), 12, -2, 31)
        @test set_buffer_header!(output_buffer, replacement) === output_buffer
        @test buffer_header(output_buffer) == replacement

        @test set_output_available!(output_buffer, false) === output_buffer
        @test unsafe_load(pointer(output)).flags ==
              native.PW_NDARRAY_FILTER_BUFFER_FLAG_OUTPUT_UNAVAILABLE
        @test set_output_available!(output_buffer, true) === output_buffer
        @test unsafe_load(pointer(output)).flags == UInt32(0)

        buffer_header(input_buffer)
        input_available(input_buffer)
        set_buffer_header!(output_buffer, replacement)
        set_output_available!(output_buffer, false)
        @test @allocated(buffer_header(input_buffer)) == 0
        @test @allocated(input_available(input_buffer)) == 0
        @test @allocated(set_buffer_header!(output_buffer, replacement)) == 0
        @test @allocated(set_output_available!(output_buffer, true)) == 0
        @test_throws MethodError set_buffer_header!(input_buffer, replacement)
        @test_throws MethodError set_output_available!(input_buffer, false)
    end

    unavailable_input = native_ndarray_filter_buffer(
        input_data;
        flags=native.PW_NDARRAY_FILTER_BUFFER_FLAG_INPUT_UNAVAILABLE,
        present=false,
    )
    GC.@preserve input_data unavailable_input begin
        inputs = NdArrayFilterBuffers{false}(
            Ptr{Cvoid}(pointer(unavailable_input)),
            UInt32(1),
        )
        input_buffer = inputs[1]
        @test !input_available(input_buffer)
        input_available(input_buffer)
        @test @allocated(input_available(input_buffer)) == 0
        @test_throws InvalidStateException data_pointer(input_buffer)
    end

    unavailable_output = native_ndarray_filter_buffer(output_data)
    GC.@preserve output_data unavailable_output begin
        outputs = NdArrayFilterBuffers{true}(
            Ptr{Cvoid}(pointer(unavailable_output)),
            UInt32(1),
        )
        @test_throws InvalidStateException set_buffer_header!(
            outputs[1],
            BufferHeader(UInt32(0), UInt32(0), 0, 0, 0),
        )
    end
end

@testset "ndarray owner properties and reset callbacks" begin
    format = NdArrayFormat(NdArray.U8, (1,); layout=NdArray.COLUMN_MAJOR)
    port = NdArrayFilterPort("input", PipeWireAO.DIRECTION_INPUT, format)
    requested = Ref(1.0)
    active = Ref(1.0)
    resets = Ref(0)
    info = SPA.PropInfo(
        "algorithm:gain",
        Pod(SPA.Choice(SPA.CHOICE_RANGE, Float64[1.0, 0.0, 10.0]));
        description="Algorithm gain",
    )
    pole_info = SPA.PropInfo(
        "algorithm:pole",
        Pod(SPA.Choice(SPA.CHOICE_RANGE, Float64[0.5, 0.0, 1.0]));
        description="Algorithm pole",
    )
    filter = NdArrayFilter(
        "test.ndarray.owner-properties",
        (port,);
        on_process=(filter, inputs, outputs) -> nothing,
        property_info=(info, pole_info),
        on_get_properties=filter -> SPA.Props(
            "algorithm:gain.requested" => requested[],
            "algorithm:gain.active" => active[],
        ),
        on_properties=(filter, properties) -> begin
            pair = only(properties.values)
            first(pair) == "algorithm:gain" || throw(ArgumentError("unexpected property"))
            requested[] = pod_value(Float64, last(pair))
        end,
        on_reset=filter -> (resets[] += 1),
        on_apply_properties=filter -> (active[] = requested[]),
        reset_control=true,
    )
    events = PipeWireAO._ndarray_filter_events(filter)

    @test events.version == UInt32(5)

    status, gain_pointer = invoke_ndarray_filter_prop_info(events, filter, UInt32(0))
    @test status == 0
    status, pole_pointer = invoke_ndarray_filter_prop_info(events, filter, UInt32(1))
    @test status == 0
    @test gain_pointer != pole_pointer
    GC.gc()
    @test SPA.PropInfo(PipeWireAO._copy_pod(gain_pointer)).name == "algorithm:gain"
    @test SPA.PropInfo(PipeWireAO._copy_pod(pole_pointer)).name == "algorithm:pole"
    @test first(invoke_ndarray_filter_prop_info(events, filter, UInt32(2))) ==
          -Base.Libc.ENOENT

    status, pointer = invoke_ndarray_filter_get_props(events, filter)
    @test status == 0
    properties = SPA.Props(PipeWireAO._copy_pod(pointer))
    @test pod_value(Float64, properties.values[1].second) == 1.0
    @test pod_value(Float64, properties.values[2].second) == 1.0

    request = Pod(props_param(SPA.Props("algorithm:gain" => 2.5)))
    @test invoke_ndarray_filter_set_props(events, filter, request) == 0
    @test requested[] == 2.5
    @test active[] == 1.0
    @test invoke_ndarray_filter_apply_props(events, filter) == 0
    @test active[] == 2.5
    @test resets[] == 0
    @test invoke_ndarray_filter_reset(events, filter) == 0
    @test resets[] == 1
    close(filter)

    @test_throws ArgumentError NdArrayFilter(
        "test.ndarray.missing-property-getter",
        (port,);
        on_process=(filter, inputs, outputs) -> nothing,
        property_info=(info,),
    )
    @test_throws ArgumentError NdArrayFilter(
        "test.ndarray.missing-property-declaration",
        (port,);
        on_process=(filter, inputs, outputs) -> nothing,
        on_apply_properties=filter -> nothing,
    )
    @test_throws ArgumentError NdArrayFilter(
        "test.ndarray.missing-reset",
        (port,);
        on_process=(filter, inputs, outputs) -> nothing,
        reset_control=true,
    )
end

@testset "idiomatic ndarray filter wrapper" begin
    schema = "org.pipewireao.test.vector/1"
    format = NdArrayFormat(
        NdArray.U8,
        (8,);
        layout=NdArray.COLUMN_MAJOR,
        rate=SPA.Fraction(UInt32(1_000), UInt32(1)),
    )
    input_port = NdArrayFilterPort(
        "input",
        PipeWireAO.DIRECTION_INPUT,
        format;
        schema,
    )
    output_port = NdArrayFilterPort(
        "output",
        PipeWireAO.DIRECTION_OUTPUT,
        format;
        schema,
    )
    @test !hasproperty(input_port, :profile)
    prepare_count = Ref(0)
    process_count = Ref(0)
    deactivate_count = Ref(0)
    filter = NdArrayFilter(
        "test.idiomatic.ndarray.filter",
        (input_port, output_port);
        on_prepare=NdArrayFilterPrepareRecorder(prepare_count),
        on_process=NdArrayFilterProcessRecorder(process_count),
        on_deactivate=NdArrayFilterDeactivateRecorder(deactivate_count),
    )
    events = PipeWireAO._ndarray_filter_events(filter)

    @test isopen(filter)
    @test !isrunning(filter)
    @test filter_name(filter) == "test.idiomatic.ndarray.filter"
    @test filter_state(filter) == PipeWireAO.NDARRAY_FILTER_STATE_UNCONNECTED
    @test last_error(filter) === nothing
    @test node_id(filter) === nothing

    metadata = UInt32(1)
    input_data = collect(UInt8, 1:8)
    output_data = zeros(UInt8, 8)
    input = native_ndarray_filter_buffer(
        input_data;
        available=metadata,
        valid=metadata,
        sequence=17,
    )
    output = native_ndarray_filter_buffer(output_data; available=metadata)
    GC.@preserve input_data output_data input output begin
        input_buffers = NdArrayFilterBuffers{false}(
            Ptr{Cvoid}(pointer(input)),
            UInt32(length(input)),
        )
        @test size(input_buffers) == (1,)
        @test Base.IndexStyle(typeof(input_buffers)) == IndexLinear()
        @test capacity(input_buffers[1]) == length(input_data)

        @test precompile(
            PipeWireAO._ndarray_filter_process,
            (typeof(filter), Ptr{NativeNdArrayFilterBuffer}, UInt32,
                Ptr{NativeNdArrayFilterBuffer}, UInt32),
        )
        @test precompile(
            ndarray_filter_process_sample,
            (typeof(events), typeof(filter), typeof(input), typeof(output)),
        )
        @test invoke_ndarray_filter_prepare(events, filter) == 0
        @test process_count[] == 0
        @test all(iszero, output_data)
        first_process = ndarray_filter_process_sample(events, filter, input, output)
        @test first_process.value == 0
        @test first_process.compile_time == 0
        @test first_process.bytes == 0
        @test output_data == input_data
        @test unsafe_load(pointer(output)).n_metas == 1
        @test buffer_header(NdArrayFilterBuffer{false}(Ptr{Cvoid}(pointer(output)))).sequence == 17

        invoke_ndarray_filter_process(events, filter, input, output)
        @test ndarray_filter_process_allocations(events, filter, input, output) == 0
    end
    @test prepare_count[] == 1
    @test process_count[] == 3
    @test invoke_ndarray_filter_deactivate(events, filter) == 0
    @test deactivate_count[] == 1

    close(filter)
    @test !isopen(filter)
    @test close(filter) === nothing

    remote_filter = NdArrayFilter(
        "test.idiomatic.ndarray.remote-filter",
        (input_port, output_port);
        remote="test.remote",
        on_process=NdArrayFilterProcessRecorder(Ref(0)),
    )
    @test_throws InvalidStateException run!(remote_filter)
    close(remote_filter)
    @test_throws InvalidStateException connect!(remote_filter)

    independent_filter = NdArrayFilter(
        "test.idiomatic.ndarray.independent-inputs",
        (input_port, output_port);
        on_process=NdArrayFilterProcessRecorder(Ref(0)),
        independent_inputs=true,
    )
    @test isopen(independent_filter)
    close(independent_filter)
    fifo_filter = NdArrayFilter(
        "test.idiomatic.ndarray.fifo-inputs",
        (input_port, output_port);
        on_process=NdArrayFilterProcessRecorder(Ref(0)),
        fifo_inputs=true,
    )
    @test isopen(fifo_filter)
    close(fifo_filter)
    @test PipeWireAO._ndarray_filter_flags(false, false, false, false, false) ==
          PipeWireAO.LibPipeWire.PW_NDARRAY_FILTER_FLAG_RT_PROCESS
    @test PipeWireAO._ndarray_filter_flags(true, true, true, true, true) ==
          PipeWireAO.LibPipeWire.PW_NDARRAY_FILTER_FLAG_RT_PROCESS |
          PipeWireAO.LibPipeWire.PW_NDARRAY_FILTER_FLAG_INDEPENDENT_INPUTS |
          PipeWireAO.LibPipeWire.PW_NDARRAY_FILTER_FLAG_FIFO_INPUTS |
          PipeWireAO.LibPipeWire.PW_NDARRAY_FILTER_FLAG_OWNER_RUN_CONTROL |
          PipeWireAO.LibPipeWire.PW_NDARRAY_FILTER_FLAG_OWNER_PROPERTIES |
          PipeWireAO.LibPipeWire.PW_NDARRAY_FILTER_FLAG_OWNER_RESET_CONTROL
end

@testset "ndarray callback adopts a foreign data-loop thread" begin
    format = NdArrayFormat(NdArray.U8, (1,); layout=NdArray.COLUMN_MAJOR)
    ports = (
        NdArrayFilterPort("input", PipeWireAO.DIRECTION_INPUT, format),
        NdArrayFilterPort("output", PipeWireAO.DIRECTION_OUTPUT, format),
    )
    pool = Ref(:unset)
    filter = NdArrayFilter(
        "test.ndarray.filter.foreign-thread",
        ports;
        on_process=NdArrayFilterThreadRecorder(pool),
    )
    events = PipeWireAO._ndarray_filter_events(filter)
    input_data = UInt8[23]
    output_data = UInt8[0]
    input = native_ndarray_filter_buffer(input_data)
    output = native_ndarray_filter_buffer(output_data)
    GC.@preserve input_data output_data input output begin
        @test invoke_ndarray_filter_process(events, filter, input, output) == 0
        @test invoke_ndarray_filter_process_on_foreign_thread(
            events,
            filter,
            input,
            output,
        ) == 0
    end
    @test pool[] === :foreign
    @test output_data == input_data
    close(filter)
end

@testset "ndarray filter callback exceptions are contained" begin
    format = NdArrayFormat(NdArray.U8, (1,); layout=NdArray.COLUMN_MAJOR)
    input_port =
        NdArrayFilterPort("input", PipeWireAO.DIRECTION_INPUT, format)
    output_port =
        NdArrayFilterPort("output", PipeWireAO.DIRECTION_OUTPUT, format)
    filter = NdArrayFilter(
        "test.ndarray.filter.exception",
        (input_port, output_port);
        on_prepare=filter -> error("contained prepare error"),
        on_process=(filter, inputs, outputs) -> error("contained callback error"),
        on_deactivate=filter -> error("contained deactivate error"),
    )
    events = PipeWireAO._ndarray_filter_events(filter)
    input_data = UInt8[1]
    output_data = UInt8[0]
    input = native_ndarray_filter_buffer(input_data)
    output = native_ndarray_filter_buffer(output_data)
    GC.@preserve input_data output_data input output begin
        @test invoke_ndarray_filter_process_on_foreign_thread(
            events,
            filter,
            input,
            output,
        ) == -Base.Libc.EFAULT
    end
    @test filter.callback_error[] isa ErrorException
    @test sprint(showerror, filter.callback_error[]) == "contained callback error"
    @test invoke_ndarray_filter_prepare(events, filter) == -Base.Libc.EFAULT
    @test invoke_ndarray_filter_deactivate(events, filter) == -Base.Libc.EFAULT
    @test sprint(showerror, filter.callback_error[]) == "contained callback error"
    close(filter)
end

@testset "deferred ndarray completion" begin
    format = NdArrayFormat(NdArray.U8, (1,); layout=NdArray.COLUMN_MAJOR)
    ports = (
        NdArrayFilterPort("input", PipeWireAO.DIRECTION_INPUT, format),
        NdArrayFilterPort("output", PipeWireAO.DIRECTION_OUTPUT, format),
    )
    filter = NdArrayFilter("test.ndarray.completion", ports; on_process=Returns(nothing))
    try
        @test_throws ArgumentError enable_completion!(filter, 0)
        @test_throws ArgumentError enable_completion!(filter, 10, 10)
        @test_throws ArgumentError enable_completion!(filter, 1, -1)
        @test_throws ArgumentError enable_completion!(filter, typemax(UInt64))
        lib = Libdl.dlopen(PipeWireAO.LibPipeWire.libpipewire_ao)
        try
            if Libdl.dlsym_e(lib, :pw_ndarray_filter_enable_completion) != C_NULL
                signal = enable_completion!(filter, 500_000, 10_000)
                try
                    @test_throws PipeWireError defer_completion!(filter)
                    @test !claim_publication!(filter)
                    @test_throws PipeWireError enable_completion!(filter, 500_000)
                finally
                    close(signal)
                end
            end
        finally
            Libdl.dlclose(lib)
        end
    finally
        close(filter)
    end
    @test_throws InvalidStateException enable_completion!(filter, 1)
    if Sys.islinux()
        fd = @ccall eventfd(UInt32(0)::Cuint, Cint(0x800)::Cint)::Cint
        @test fd >= 0
        signal = NdArrayCompletion(fd)
        try
            @test signal() === nothing
            value = Ref(UInt64(0))
            @test (@ccall eventfd_read(fd::Cint, value::Ref{UInt64})::Cint) == 0
            @test value[] == 1
        finally
            close(signal)
        end
        @test close(signal) === nothing
        @test_throws InvalidStateException signal()
    end
end
