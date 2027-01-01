const std = @import("std");

/// What a project that depends on parley builds: `parley`, on std, aegis,
/// strand and almanac alone, which is all a server or a client over stdio
/// needs. The modules over it are made when a build asks for them, each by a
/// function named for it: `http`, `process`, `oauth` and `validation`. uplink,
/// conduit, clearance and strand_schema are lazy dependencies those functions
/// ask for, so a program fetches what the modules it takes need and no more.
/// No build options: a library takes every dependency with its default
/// options, so every project reaching parley builds the same one.
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    _ = b.addModule("parley", .{
        .root_source_file = b.path("src/parley.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "aegis", .module = b.dependency("aegis", .{ .target = target, .optimize = optimize }).module("aegis") },
            .{ .name = "strand", .module = b.dependency("strand", .{ .target = target, .optimize = optimize }).module("strand") },
            // almanac writes a task's times.
            .{ .name = "almanac", .module = b.dependency("almanac", .{ .target = target, .optimize = optimize }).module("almanac") },
        },
    });
}

/// `parley.http`, Streamable HTTP on uplink, of the parley instance `dep`: on
/// that instance's `parley`, for its target and in its mode. Made on the first
/// ask and kept with the instance, so whatever asks one instance gets one
/// module. Null until uplink is fetched: return from `build`, and Zig fetches
/// it and runs the build again.
///
///     const parley = b.dependency("parley", .{ .target = target, .optimize = optimize });
///     const http = @import("parley").http(parley) orelse return;
///     program.root_module.addImport("parley.http", http);
pub fn http(dep: *std.Build.Dependency) ?*std.Build.Module {
    const d = dep.builder;
    if (d.modules.get("parley.http")) |made| return made;
    const core = dep.module("parley");
    const target = core.resolved_target.?;
    const optimize = core.optimize.?;
    const uplink = d.dependencyLazy("uplink", .{ .target = target, .optimize = optimize }) catch return null;
    return d.addModule("parley.http", .{
        .root_source_file = d.path("src/http.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "aegis", .module = d.dependency("aegis", .{ .target = target, .optimize = optimize }).module("aegis") },
            .{ .name = "strand", .module = d.dependency("strand", .{ .target = target, .optimize = optimize }).module("strand") },
            .{ .name = "parley", .module = core },
            .{ .name = "uplink", .module = uplink.module("uplink") },
        },
    });
}

/// `parley.process`, a server launched as a child process, on conduit: made
/// and kept as `http` is, and null until conduit is fetched.
pub fn process(dep: *std.Build.Dependency) ?*std.Build.Module {
    const d = dep.builder;
    if (d.modules.get("parley.process")) |made| return made;
    const core = dep.module("parley");
    const target = core.resolved_target.?;
    const optimize = core.optimize.?;
    const conduit = d.dependencyLazy("conduit", .{ .target = target, .optimize = optimize }) catch return null;
    return d.addModule("parley.process", .{
        .root_source_file = d.path("src/process.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "aegis", .module = d.dependency("aegis", .{ .target = target, .optimize = optimize }).module("aegis") },
            .{ .name = "parley", .module = core },
            .{ .name = "conduit", .module = conduit.module("conduit") },
        },
    });
}

/// `parley.oauth`, MCP's authorization on clearance's OAuth 2.1 and on this
/// instance's `parley.http`: made and kept as `http` is, and null until
/// clearance and uplink are fetched.
pub fn oauth(dep: *std.Build.Dependency) ?*std.Build.Module {
    // std's lazyImport compares every package of the tree at comptime: a tree
    // of a few dozen passes the default branch quota.
    @setEvalBranchQuota(10_000);
    const d = dep.builder;
    if (d.modules.get("parley.oauth")) |made| return made;
    const core = dep.module("parley");
    const target = core.resolved_target.?;
    const optimize = core.optimize.?;
    // `http` asks for uplink before clearance is asked for, and what it made is
    // looked at after: one pass marks both.
    const asked = http(dep);
    const clearance_build = d.lazyImport(@This(), "clearance") orelse return null;
    const clearance = d.dependencyLazy("clearance", .{ .target = target, .optimize = optimize }) catch return null;
    const flows = clearance_build.oauth(clearance) orelse return null;
    const over_http = asked orelse return null;
    const uplink = d.dependencyLazy("uplink", .{ .target = target, .optimize = optimize }) catch return null;
    return d.addModule("parley.oauth", .{
        .root_source_file = d.path("src/oauth.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "aegis", .module = d.dependency("aegis", .{ .target = target, .optimize = optimize }).module("aegis") },
            .{ .name = "parley", .module = core },
            .{ .name = "parley.http", .module = over_http },
            .{ .name = "uplink", .module = uplink.module("uplink") },
            .{ .name = "clearance.oauth", .module = flows },
        },
    });
}

/// `parley.validation`, JSON Schema validation through strand_schema, the
/// validator a client or a server is given: made and kept as `http` is, and
/// null until strand_schema is fetched.
pub fn validation(dep: *std.Build.Dependency) ?*std.Build.Module {
    const d = dep.builder;
    if (d.modules.get("parley.validation")) |made| return made;
    const core = dep.module("parley");
    const target = core.resolved_target.?;
    const optimize = core.optimize.?;
    const strand_schema = d.dependencyLazy("strand_schema", .{ .target = target, .optimize = optimize }) catch return null;
    return d.addModule("parley.validation", .{
        .root_source_file = d.path("src/validation.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "parley", .module = core },
            .{ .name = "strand_schema", .module = strand_schema.module("strand_schema") },
        },
    });
}

/// How many programs test the messages of the Language Server Protocol.
const lsp_groups = 6;

/// parley's development: its tests, its properties, the example and the
/// benchmarks, under preflight's gate. Run through bay.
pub fn dev(b: *std.Build, tools: type) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const test_filter = b.option([]const u8, "test-filter", "Select tests by name");
    const package = b.dependency("parley", .{ .target = target, .optimize = optimize });
    const p = package.builder;
    const module = package.module("parley");
    // The modules over it are made before any is taken, so one pass marks every
    // package they need. Where one is not fetched yet the build ends at the
    // first `module` or `dependency` below that lacks it, before Zig checks the
    // options it was given: `addCi` declares the gate's at the end.
    _ = .{ http(package), process(package), oauth(package), validation(package) };
    const strand = p.dependency("strand", .{ .target = target, .optimize = optimize });
    const filters: []const []const u8 = if (test_filter) |filter| &.{filter} else &.{};

    const test_step = b.step("test", "Run the tests, the example and each benchmark once");
    const check = b.step("check", "Compile the tests, the example and the benchmarks without running them");

    const shakedown = b.dependency("shakedown", .{ .target = target, .optimize = optimize }).module("shakedown");

    // parley.lsp's types are written from the protocol's model of itself. The
    // generator runs on the build host, for its baseline CPU: in CI a binary
    // built on one runner runs on another.
    var tool_query = tools.preflight.toolTarget(b).query;
    tool_query.cpu_model = .baseline;
    const host = b.resolveTargetQuery(tool_query);
    const generator = b.addExecutable(.{
        .name = "lsp-types",
        .root_module = b.createModule(.{
            .root_source_file = p.path("tools/lsp_types.zig"),
            .target = host,
            .optimize = .safe,
            .imports = &.{
                .{ .name = "aegis", .module = p.dependency("aegis", .{ .target = host, .optimize = .safe }).module("aegis") },
                .{ .name = "strand", .module = p.dependency("strand", .{ .target = host, .optimize = .safe }).module("strand") },
            },
        }),
    });
    const model_and_types: []const []const u8 = &.{ "testdata/lsp/metaModel.json", "src/lsp/types.zig" };
    const write_types = b.addRunArtifact(generator);
    write_types.setCwd(p.path("."));
    write_types.addArgs(model_and_types);
    write_types.has_side_effects = true;
    b.step("lsp-types", "Write src/lsp/types.zig from testdata/lsp/metaModel.json").dependOn(&write_types.step);
    const compare_types = b.addRunArtifact(generator);
    compare_types.setCwd(p.path("."));
    compare_types.addArgs(model_and_types);
    compare_types.addArg("--check");
    compare_types.has_side_effects = true;
    const check_types = b.step("check-lsp-types", "Fail unless src/lsp/types.zig is what the generator writes");
    check_types.dependOn(&compare_types.step);
    test_step.dependOn(check_types);
    check.dependOn(&generator.step);

    // The suite alone, in the mode asked for: what ThreadSanitizer runs.
    // parley's own tests run in its module; those of the modules beside it
    // are one more program, as each in its own compiled uplink and cloak again.
    const tests = suite(b, "parley-tests", target, optimize, filters);
    const uplink_package = p.dependency("uplink", .{ .target = target, .optimize = optimize });
    const unit = b.step("unit", "Run the test suite alone");
    const tests_run = b.addRunArtifact(tests);
    unit.dependOn(&tests_run.step);
    test_step.dependOn(unit);
    check.dependOn(&tests.step);
    // Each protocol that stands on `Peer` alone is a program of its own, and ACP's types another:
    // one program with them all takes more memory to compile than a small machine has.
    const protocols_tests: [3]*std.Build.Step.Compile = .{
        protocolSuite(b, "parley-acp-types-tests", "src/acp_types_test.zig", target, optimize, filters),
        protocolSuite(b, "parley-acp-tests", "src/acp_test.zig", target, optimize, filters),
        protocolSuite(b, "parley-lsp-server-tests", "src/lsp_test.zig", target, optimize, filters),
    };
    for (protocols_tests) |program| {
        unit.dependOn(&b.addRunArtifact(program).step);
        check.dependOn(&program.step);
    }

    // parley.oauth's tests sign tokens with a cloak key: an authorization
    // server, a guarded endpoint and a client signing in, over loopback.
    const clearance_package = p.dependency("clearance", .{ .target = target, .optimize = optimize });
    const cloak = clearance_package.builder.dependency("cloak", .{ .target = target, .optimize = optimize }).module("cloak");
    // parley.process's tests launch a real server: the fixture, built here
    // and named to them by their run.
    const fixture = fixtureServer(b, "parley-fixture-server", target, optimize) orelse return;
    const modules_tests = b.addTest(.{ .name = "parley-modules-tests", .filters = filters, .root_module = b.createModule(.{
        .root_source_file = p.path("src/modules_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "parley", .module = package.module("parley") },
            .{ .name = "parley.http", .module = package.module("parley.http") },
            .{ .name = "parley.oauth", .module = package.module("parley.oauth") },
            .{ .name = "parley.process", .module = package.module("parley.process") },
            .{ .name = "uplink", .module = uplink_package.module("uplink") },
            .{ .name = "clearance", .module = clearance_package.module("clearance") },
            .{ .name = "clearance.oauth", .module = clearance_package.module("clearance.oauth") },
            .{ .name = "cloak", .module = cloak },
            .{ .name = "shakedown", .module = shakedown },
        },
    }) });
    const modules_run = b.addRunArtifact(modules_tests);
    // The run's, not an option: an option would have the tests' compile, and any check of it, build the server first.
    modules_run.addPrefixedFileArg("--preflight-env=PARLEY_FIXTURE_SERVER=", fixture.getEmittedBin());
    modules_run.step.dependOn(&tests_run.step);
    unit.dependOn(&modules_run.step);
    check.dependOn(&modules_tests.step);
    // What no program can reach of parley.http is tested in the module itself:
    // Zig runs the tests of a binary's root module, not of those it imports.
    const http_tests = b.addTest(.{ .name = "parley-http-tests", .filters = filters, .root_module = package.module("parley.http") });
    unit.dependOn(&b.addRunArtifact(http_tests).step);
    check.dependOn(&http_tests.step);
    // The types of the Language Server Protocol are more than the rest of parley has, and each
    // message's are compiled where it is read: its messages are dealt out to programs of their
    // own, so that none takes more memory or time to compile than a small machine has.
    const lsp_imports: []const std.Build.Module.Import = &.{
        .{ .name = "parley", .module = module },
        .{ .name = "strand", .module = strand.module("strand") },
        .{ .name = "shakedown", .module = shakedown },
        .{ .name = "testdata", .module = module.import_table.get("testdata").? }, // given by `suite`
    };
    var lsp_tests: [1 + lsp_groups]*std.Build.Step.Compile = undefined;
    for (&lsp_tests, 0..) |*program, i| {
        program.* = b.addTest(.{
            .name = if (i == 0) "parley-lsp-types-tests" else b.fmt("parley-lsp-messages-{d}-tests", .{i}),
            .filters = filters,
            .root_module = b.createModule(.{
                .root_source_file = p.path(if (i == 0) "src/lsp/types_test.zig" else "src/lsp/messages_test.zig"),
                .target = target,
                .optimize = optimize,
                .imports = lsp_imports,
            }),
        });
        if (i != 0) {
            const group = b.addOptions();
            group.addOption(usize, "count", lsp_groups);
            group.addOption(usize, "index", i - 1);
            program.*.root_module.addOptions("group", group);
        }
        unit.dependOn(&b.addRunArtifact(program.*).step);
        check.dependOn(&program.*.step);
    }
    b.step("fixture-server", "Build the server the process tests launch, into zig-out/bin").dependOn(&b.addInstallArtifact(fixture, .{}).step);

    // The properties alone, every test of the binary a property: what the
    // fuzzer runs over every parser of what a peer sends.
    const properties = suite(b, "parley-properties", target, optimize, &.{"property_test."});
    const http_properties = b.addTest(.{ .name = "parley-http-properties", .root_module = b.createModule(.{
        .root_source_file = p.path("src/http/property_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "parley.http", .module = package.module("parley.http") },
            .{ .name = "shakedown", .module = shakedown },
        },
    }) });
    const acp_properties = protocolSuite(b, "parley-acp-properties", "src/acp_types_test.zig", target, optimize, &.{"property_test."});
    const properties_step = b.step("properties", "Run the properties alone");
    properties_step.dependOn(&b.addRunArtifact(properties).step);
    properties_step.dependOn(&b.addRunArtifact(http_properties).step);
    properties_step.dependOn(&b.addRunArtifact(acp_properties).step);
    check.dependOn(&properties.step);
    check.dependOn(&acp_properties.step);
    check.dependOn(&http_properties.step);

    // examples/usage.zig is also README.md's Usage blocks (bay docs --
    // usage), so the code a reader copies is code the tests run.
    const example = b.addExecutable(.{
        .name = "usage",
        .root_module = b.createModule(.{
            .root_source_file = p.path("examples/usage.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "parley", .module = module },
                .{ .name = "parley.http", .module = package.module("parley.http") },
                .{ .name = "parley.process", .module = package.module("parley.process") },
                .{ .name = "parley.validation", .module = package.module("parley.validation") },
            },
        }),
    });
    const examples = b.step("examples", "Build and run the examples");
    examples.dependOn(&b.addRunArtifact(example).step);
    test_step.dependOn(examples);
    check.dependOn(&example.step);
    b.getInstallStep().dependOn(check);

    // A server over stdio for a client to launch: `bay stdio-server`. It is the first block of
    // README.md's Usage too, so parley.process's tests launch it and call it, as a client does.
    const stdio_server = b.addExecutable(.{
        .name = "stdio-server",
        .root_module = b.createModule(.{
            .root_source_file = p.path("examples/stdio_server.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "parley", .module = module },
                .{ .name = "parley.validation", .module = package.module("parley.validation") },
            },
        }),
    });
    b.step("stdio-server", "Build the example stdio server into zig-out/bin").dependOn(&b.addInstallArtifact(stdio_server, .{}).step);
    check.dependOn(&stdio_server.step);
    modules_run.addPrefixedFileArg("--preflight-env=PARLEY_STDIO_SERVER=", stdio_server.getEmittedBin());

    // The server the official conformance suite drives, by hand:
    // `bay conformance-server -- --port 3000`. CI compiles it.
    const conformance = b.addExecutable(.{
        .name = "conformance-server",
        .root_module = b.createModule(.{
            .root_source_file = p.path("conformance/server.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "parley", .module = module },
                .{ .name = "parley.http", .module = package.module("parley.http") },
                .{ .name = "parley.validation", .module = package.module("parley.validation") },
                .{ .name = "uplink", .module = uplink_package.module("uplink") },
                .{ .name = "strand", .module = strand.module("strand") },
            },
        }),
    });
    const conformance_run = b.addRunArtifact(conformance);
    conformance_run.addPassthruArgs();
    b.step("conformance-server", "Serve the conformance suite's scenarios: -- --port <port>").dependOn(&conformance_run.step);
    check.dependOn(&conformance.step);
    // The client the suite runs, installed for its --command:
    // `bay conformance-client` puts it in zig-out/bin.
    const conformance_client = b.addExecutable(.{
        .name = "conformance-client",
        .root_module = b.createModule(.{
            .root_source_file = p.path("conformance/client.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "parley", .module = module },
                .{ .name = "parley.http", .module = package.module("parley.http") },
                .{ .name = "parley.oauth", .module = package.module("parley.oauth") },
                .{ .name = "parley.validation", .module = package.module("parley.validation") },
                .{ .name = "uplink", .module = uplink_package.module("uplink") },
                .{ .name = "strand", .module = strand.module("strand") },
                .{ .name = "clearance", .module = clearance_package.module("clearance") },
                .{ .name = "cloak", .module = clearance_package.builder.dependency("cloak", .{ .target = target, .optimize = optimize }).module("cloak") },
            },
        }),
    });
    b.step("conformance-client", "Build the client the conformance suite runs, into zig-out/bin").dependOn(&b.addInstallArtifact(conformance_client, .{}).step);
    check.dependOn(&conformance_client.step);

    // A project that depends on parley by path, with nothing to fetch from:
    // it takes `parley`, and each module over it from the function that makes
    // it. What those need is fetched already, as all were asked for first.
    tools.preflight.addConsumerCheck(b, p, .{
        .package = "parley",
        .program = p.path("ci/consumer.zig"),
        .modules = &.{"parley"},
        .functions = &.{ "http", "process", "oauth", "validation" },
    });
    tools.preflight.addCi(b, p, .{
        .tests = test_step,
        // Compiled apart: three suites start as each compile job does, one to a job where a leg's
        // compile is split; the others follow, the longest first (ReleaseSafe on a Mac: the example
        // 9 min, the modules 4, the longest of the LSP messages 3, every other 2 or less).
        .compiles = .{ .first = &.{ modules_tests, tests, protocols_tests[0] }, .then = &([_]*std.Build.Step.Compile{example} ++ protocols_tests[1..].* ++ lsp_tests ++ .{fixture}) },
        // The release tier fuzzes the properties and runs the suite under
        // ThreadSanitizer.
        .hardened = .{ .fuzz_step = "properties", .tsan_step = "unit" },
        // `bay bench` times them in ReleaseFast, by hand; never timed in CI,
        // where `bay test` runs each row once.
        .bench = .{
            .programs = &.{.{ .name = "parley-bench", .source = "bench/main.zig" }},
            .imports = tools.preflight.Bench.importsFrom(benchImports),
            .target = target,
            .optimize = optimize,
        },
    });
}

/// The tests run in the `parley` module itself, which gets shakedown for
/// them, so a test binary holds one parley.
fn suite(b: *std.Build, name: []const u8, target: std.Build.ResolvedTarget, optimize: std.lang.Optimize, filters: []const []const u8) *std.Build.Step.Compile {
    const package = b.dependency("parley", .{ .target = target, .optimize = optimize });
    const module = package.module("parley");
    if (module.import_table.get("shakedown") == null) {
        module.addImport("shakedown", b.dependency("shakedown", .{ .target = target, .optimize = optimize }).module("shakedown"));
        // The validation tests give their clients and servers strand_schema's
        // validator: the one place parley's own module meets the module above it.
        module.addImport("parley.validation", package.module("parley.validation")); // made by `dev`
        // Examples and schemas the tests read, outside src/ and the paths a project fetches.
        module.addImport("testdata", b.createModule(.{ .root_source_file = package.path("testdata/root.zig") }));
    }
    return b.addTest(.{ .name = name, .filters = filters, .root_module = module });
}

/// The tests that the file `path` names, over the sources themselves and what
/// parley's module imports.
fn protocolSuite(b: *std.Build, name: []const u8, path: []const u8, target: std.Build.ResolvedTarget, optimize: std.lang.Optimize, filters: []const []const u8) *std.Build.Step.Compile {
    const package = b.dependency("parley", .{ .target = target, .optimize = optimize });
    const root = b.createModule(.{ .root_source_file = package.path(path), .target = target, .optimize = optimize });
    const given = package.module("parley").import_table; // with the tests' own, by `suite`
    for ([_][]const u8{ "aegis", "almanac", "strand", "shakedown", "testdata" }) |import| root.addImport(import, given.get(import).?);
    return b.addTest(.{ .name = name, .filters = filters, .root_module = root });
}

/// The server the process tests and the benchmarks launch
/// (src/testing/server.zig), in the mode asked for: over stdio or HTTP, on
/// a reactor runtime. Null until uplink is fetched.
fn fixtureServer(b: *std.Build, name: []const u8, target: std.Build.ResolvedTarget, optimize: std.lang.Optimize) ?*std.Build.Step.Compile {
    return b.addExecutable(.{ .name = name, .root_module = fixtureModule(b, target, optimize) orelse return null });
}

/// The server's module: the tests' server is a program of it, and the
/// benchmark holds it, to launch itself as the server it drives.
fn fixtureModule(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.lang.Optimize) ?*std.Build.Module {
    const package = b.dependency("parley", .{ .target = target, .optimize = optimize });
    const over_http = http(package) orelse return null;
    const uplink = package.builder.dependencyLazy("uplink", .{ .target = target, .optimize = optimize }) catch return null;
    const reactor = uplink.builder.dependency("reactor", .{ .target = target, .optimize = optimize });
    return b.createModule(.{
        .root_source_file = package.path("src/testing/server.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "parley", .module = package.module("parley") },
            .{ .name = "parley.http", .module = over_http },
            .{ .name = "uplink", .module = uplink.module("uplink") },
            .{ .name = "reactor", .module = reactor.module("reactor") },
        },
    });
}

/// parley again, in the mode a benchmark builds in: an imported module keeps
/// its own mode, so a ReleaseFast benchmark over the Debug module would time
/// the Debug module. `b` is the development build; preflight adds shakedown.
/// With it what the process rows drive: conduit to launch a server and read
/// its memory, uplink's client for HTTP, and the fixture server, which the
/// benchmark becomes when it starts itself with `--fixture-server`.
fn benchImports(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.lang.Optimize) []const std.Build.Module.Import {
    const package = b.dependency("parley", .{ .target = target, .optimize = optimize });
    const p = package.builder;
    const conduit = p.dependency("conduit", .{ .target = target, .optimize = optimize });
    const uplink = p.dependency("uplink", .{ .target = target, .optimize = optimize });
    const server = fixtureModule(b, target, optimize).?; // the configure pass reaching benchmarks has fetched uplink, and reactor with it
    return b.allocator.dupe(std.Build.Module.Import, &.{
        .{ .name = "parley", .module = package.module("parley") },
        .{ .name = "conduit", .module = conduit.module("conduit") },
        .{ .name = "uplink", .module = uplink.module("uplink") },
        .{ .name = "fixture_server", .module = server },
    }) catch @panic("OOM");
}
