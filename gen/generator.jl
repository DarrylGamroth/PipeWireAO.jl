using Clang.Generators
using PipeWireAO_jll

const EXPORTED_INLINE_APIS = [
    "SPA_API_FORMAT_UTILS",
    "SPA_API_HOOK",
    "SPA_API_META",
    "SPA_API_NDARRAY_UTILS",
    "PW_API_CLIENT_IMPL",
    "PW_API_CORE_IMPL",
    "PW_API_DEVICE_IMPL",
    "PW_API_FACTORY_IMPL",
    "PW_API_LINK_IMPL",
    "PW_API_LOOP_IMPL",
    "PW_API_MODULE_IMPL",
    "PW_API_NODE_IMPL",
    "PW_API_PORT_IMPL",
    "PW_API_REGISTRY_IMPL",
    "PW_API_THREAD_IMPL",
]

# Bind only the SDK macros used by the managed API. A changed version needs a
# review of the methods and callback tables before the binding advertises it.
const INTERFACES = [
    :Core => 4, :Registry => 3, :Client => 3, :ClientNode => 8, :Device => 4,
    :Factory => 3, :Link => 3, :Metadata => 3, :Module => 3, :Node => 3,
    :Port => 3, :Profiler => 3,
]
const EVENT_VERSIONS = [
    :CORE => 1, :REGISTRY => 0, :CLIENT => 0, :DEVICE => 0, :FACTORY => 0,
    :LINK => 0, :METADATA => 0, :MODULE => 0, :NODE => 0, :PORT => 0, :PROFILER => 0,
    :FILTER => 1, :IMPL_MODULE => 0, :NDARRAY_FILTER => 6, :PROXY => 1, :STREAM => 2,
]

function emit_sdk_constants!(dag)
    nodes = get_nodes(dag)
    macro_node(id) = only(
        n for n in nodes if n.id == id && n.type isa Generators.MacroDefault
    )

    # Interface names are adjacent C string literals with a shared macro prefix.
    function sdk_string(id)
        tokens = collect(Generators.tokenize(macro_node(id).cursor))
        return join(map(tokens[2:end]) do token
            value = Meta.parse(token.text)
            value isa String && return value
            value isa Symbol && startswith(String(value), "PW_TYPE_INFO_") ||
                error("unsupported SDK string token in $id")
            return sdk_string(value)
        end)
    end
    function emit_version(id, reviewed)
        node = macro_node(id)
        tokens = collect(Generators.tokenize(node.cursor))
        literal = only(tokens[2:end]).text
        value = parse(UInt32, rstrip(literal, ('u', 'U')))
        value == reviewed || error("review $id before changing $reviewed to $value")
        push!(node.exprs, :(const $id = $value))
    end
    for (name, version) in INTERFACES
        id = Symbol(:PW_TYPE_INTERFACE_, name)
        value = sdk_string(id)
        push!(macro_node(id).exprs, :(const $id = $value))
        suffix = name === :ClientNode ? "CLIENT_NODE" : uppercase(String(name))
        emit_version(Symbol(:PW_VERSION_, suffix), version)
    end
    for (name, version) in EVENT_VERSIONS
        emit_version(Symbol(:PW_VERSION_, name, :_EVENTS), version)
    end
    emit_version(:PW_VERSION_NDARRAY_FILTER_CONFIG, 0)

    # SPA_RESULT_IS_ASYNC tests the tag in a nonnegative method result.
    tag = macro_node(:SPA_ASYNC_BIT)
    tokens = collect(Generators.tokenize(tag.cursor))
    shift = Meta.parse(join(token.text for token in tokens[2:end]))
    shift == :(1 << 30) || error("review the SPA async result encoding")
    bit = Cint(1) << shift.args[3]
    push!(tag.exprs, :(const SPA_ASYNC_BIT = Cint($bit)))
    for id in (:PW_CLIENT_NODE_FACTORY, :PW_LINK_FACTORY, :PW_SPA_NODE_FACTORY)
        value = sdk_string(id)
        push!(macro_node(id).exprs, :(const $id = $value))
    end
end

cd(@__DIR__) do
    include_root = get(
        ENV,
        "PIPEWIREAO_INCLUDE_ROOT",
        joinpath(PipeWireAO_jll.artifact_dir, "include"),
    )
    pipewire_include = joinpath(include_root, "pipewire-ao-5.0")
    spa_include = joinpath(include_root, "spa-ao-5.0")
    headers = [
        joinpath(pipewire_include, "pipewire", "pipewire.h"),
        joinpath(pipewire_include, "pipewire", "impl-module.h"),
        joinpath(pipewire_include, "pipewire", "extensions", "metadata.h"),
        joinpath(pipewire_include, "pipewire", "extensions", "profiler.h"),
        joinpath(spa_include, "spa", "param", "buffers.h"),
        joinpath(spa_include, "spa", "param", "latency.h"),
        joinpath(spa_include, "spa", "param", "port-config.h"),
        joinpath(spa_include, "spa", "param", "profile.h"),
        joinpath(spa_include, "spa", "param", "props.h"),
        joinpath(spa_include, "spa", "param", "route.h"),
        joinpath(spa_include, "spa", "param", "tag.h"),
        joinpath(spa_include, "spa", "param", "format.h"),
        joinpath(spa_include, "spa", "param", "audio", "format.h"),
        joinpath(spa_include, "spa", "param", "audio", "raw.h"),
        joinpath(spa_include, "spa", "param", "video", "format.h"),
        joinpath(spa_include, "spa", "param", "video", "raw.h"),
        joinpath(spa_include, "spa", "param", "ndarray-utils.h"),
        joinpath(spa_include, "spa", "utils", "hook.h"),
        joinpath(pipewire_include, "pipewire", "extensions", "client-node.h"),
        joinpath(spa_include, "spa", "utils", "result.h"),
    ]

    all(isfile, headers) || error("one or more PipeWire headers were not found")

    options = load_options("generator.toml")
    args = get_default_args()
    append!(args, ["-I$pipewire_include", "-I$spa_include"])

    # The client and SPA headers declare these functions as static inline for
    # normal C consumers. Present the exported subsets as ordinary functions
    # to Clang.jl so their wrappers call the corresponding JLL library.
    append!(args, ["-D$name=" for name in EXPORTED_INLINE_APIS])

    output_path = normpath(@__DIR__, options["general"]["output_file_path"])
    mkpath(dirname(output_path))

    context = create_context(headers, args, options)
    build!(context, BUILDSTAGE_NO_PRINTING)
    emit_sdk_constants!(context.dag)
    build!(context, BUILDSTAGE_PRINTING_ONLY)
    # Keep the regeneration contract visible before the generated module.
    output = read(output_path, String)
    write(output_path, "# Generated by gen/generator.jl from PipeWireAO headers; regenerate with PIPEWIREAO_INCLUDE_ROOT and julia --project=gen gen/generator.jl. Do not edit.\n", output)
end
