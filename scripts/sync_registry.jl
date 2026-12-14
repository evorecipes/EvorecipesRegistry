#!/usr/bin/env julia
# Populate or refresh EvorecipesRegistry from sibling package Project.toml files.
# Preserves previously registered versions in Versions.toml / Deps.toml / Compat.toml
# and preserves existing Registry.toml entries unless --prune is passed.
#
# Usage:
#   julia EvorecipesRegistry/scripts/sync_registry.jl [workspace_dir] [--only=RepoA.jl,RepoB.jl] [--extra=/path/to/pkg1,/path/to/pkg2] [--prune]

using TOML
using Pkg
using SHA

const REGISTRY_DIR = normpath(joinpath(@__DIR__, ".."))
const REGISTRY_UUID = "71af43a0-33cb-4a7d-a911-3ec2eedfaa6e"
const REGISTRY_NAME = "EvorecipesRegistry"
const REGISTRY_REPO = "https://github.com/evorecipes/EvorecipesRegistry.git"
const REGISTRY_DESC = "Julia package registry for the github.com/evorecipes evolutionary, phylogenetic, and phylodynamic modeling suite"

# Private or non-public repositories excluded from the public registry
const EXCLUDED_REPOS = Set([
    REGISTRY_NAME,
    "PhyloPapers.jl",
    "SLiM.jl",
    "evorecipes.github.io",
])

function parse_cli_args(args)
    workspace = normpath(joinpath(REGISTRY_DIR, ".."))
    only_repos = nothing
    extra_dirs = String[]
    prune = false
    for a in args
        if startswith(a, "--only=")
            names = filter(!isempty, strip.(split(a[8:end], ",")))
            only_repos = Set(String.(names))
        elseif startswith(a, "--extra=")
            for p in filter(!isempty, strip.(split(a[9:end], ",")))
                push!(extra_dirs, abspath(String(p)))
            end
        elseif a == "--prune"
            prune = true
        elseif !startswith(a, "-")
            workspace = abspath(a)
        else
            error("Unknown option: $a")
        end
    end
    return (; workspace, only_repos, extra_dirs, prune)
end

function tree_sha_for_repo(repo_dir::String)
    # Prefer git HEAD tree hash when available and clean/committed; fallback to Pkg.GitTools.tree_hash
    if isdir(joinpath(repo_dir, ".git"))
        try
            status = strip(read(pipeline(`git -C $repo_dir status --porcelain`; stderr=devnull), String))
            if !isempty(status)
                @warn "Repository has uncommitted changes; registering HEAD^{tree} (commit and push before publishing)" repo_dir
            end
            sha = strip(read(pipeline(`git -C $repo_dir rev-parse "HEAD^{tree}"`; stderr=devnull), String))
            if length(sha) == 40 && all(c -> isxdigit(c), sha)
                return sha
            end
        catch
        end
    end
    return bytes2hex(Pkg.GitTools.tree_hash(repo_dir))
end

function repo_url_for_dir(repo_dir::String, pkg_name::String)
    if isdir(joinpath(repo_dir, ".git"))
        try
            raw = strip(read(pipeline(`git -C $repo_dir remote get-url origin`; stderr=devnull), String))
            if startswith(raw, "git@github.com:")
                raw = "https://github.com/" * raw[length("git@github.com:")+1:end]
            end
            if startswith(raw, "https://github.com/")
                return endswith(raw, ".git") ? raw : raw * ".git"
            end
        catch
        end
    end
    return "https://github.com/evorecipes/$(pkg_name).jl.git"
end

function load_package_dir(dir::String)
    isdir(dir) || return nothing
    proj_path = joinpath(dir, "Project.toml")
    isfile(proj_path) || return nothing
    proj = TOML.parsefile(proj_path)
    (haskey(proj, "name") && haskey(proj, "uuid") && haskey(proj, "version")) || return nothing
    pkg_name = String(proj["name"])
    return (
        dir = dir,
        repo_dir = basename(dir),
        repo_url = repo_url_for_dir(dir, pkg_name),
        name = pkg_name,
        uuid = String(proj["uuid"]),
        version = String(proj["version"]),
        deps = get(proj, "deps", Dict{String,Any}()),
        weakdeps = get(proj, "weakdeps", Dict{String,Any}()),
        compat = get(proj, "compat", Dict{String,Any}()),
    )
end

function collect_packages(workspace::String, only_repos::Union{Nothing,Set{String}}, extra_dirs::Vector{String})
    pkgs = NamedTuple[]
    seen_uuids = Set{String}()

    for entry in sort(readdir(workspace))
        entry in EXCLUDED_REPOS && continue
        only_repos !== nothing && !(entry in only_repos) && continue
        dir = joinpath(workspace, entry)
        p = load_package_dir(dir)
        p === nothing && continue
        p.uuid in seen_uuids && continue
        push!(seen_uuids, p.uuid)
        push!(pkgs, p)
    end

    for dir in extra_dirs
        p = load_package_dir(dir)
        p === nothing && error("No valid Julia package Project.toml found at --extra path: $dir")
        if only_repos !== nothing && !(p.repo_dir in only_repos) && !("$(p.name).jl" in only_repos) && !(p.name in only_repos)
            continue
        end
        p.uuid in seen_uuids && continue
        push!(seen_uuids, p.uuid)
        push!(pkgs, p)
    end

    sort!(pkgs; by = p -> p.name)
    return pkgs
end

function read_toml_or_empty(path::String)
    return isfile(path) ? TOML.parsefile(path) : Dict{String,Any}()
end

function write_toml_sorted(path::String, d::AbstractDict)
    mkpath(dirname(path))
    open(path, "w") do io
        TOML.print(io, d; sorted=true)
    end
end

function encode_compat_value(vs::AbstractString)
    spec = Pkg.Versions.semver_spec(String(vs))
    ranges = [string(r) for r in spec.ranges]
    return length(ranges) == 1 ? ranges[1] : ranges
end

function registry_version_string(raw::AbstractString)
    vn = VersionNumber(raw)
    base = "$(vn.major).$(vn.minor).$(vn.patch)"
    if isempty(vn.build)
        return base
    else
        return base * "+" * join(vn.build, ".")
    end
end

function sync!(; workspace::String, only_repos::Union{Nothing,Set{String}}, extra_dirs::Vector{String}, prune::Bool)
    pkgs = collect_packages(workspace, only_repos, extra_dirs)
    isempty(pkgs) && error("No Julia packages found in $workspace")

    reg_path = joinpath(REGISTRY_DIR, "Registry.toml")
    reg_packages = if !prune && isfile(reg_path)
        copy(get(TOML.parsefile(reg_path), "packages", Dict{String,Any}()))
    else
        Dict{String,Any}()
    end

    for p in pkgs
        letter = uppercase(string(first(p.name)))
        rel_path = joinpath(letter, p.name)
        pkg_dir = joinpath(REGISTRY_DIR, rel_path)
        mkpath(pkg_dir)

        reg_packages[p.uuid] = Dict("name" => p.name, "path" => rel_path)

        # Package.toml
        pkg_toml = Dict(
            "name" => p.name,
            "uuid" => p.uuid,
            "repo" => p.repo_url,
        )
        write_toml_sorted(joinpath(pkg_dir, "Package.toml"), pkg_toml)

        # Versions.toml — merge into existing versions so prior releases remain resolvable
        reg_ver = registry_version_string(p.version)
        tsha = tree_sha_for_repo(p.dir)
        versions_path = joinpath(pkg_dir, "Versions.toml")
        versions_toml = read_toml_or_empty(versions_path)
        versions_toml[reg_ver] = Dict("git-tree-sha1" => tsha)
        write_toml_sorted(versions_path, versions_toml)

        # Deps.toml (core deps) — preserve prior version blocks
        deps_path = joinpath(pkg_dir, "Deps.toml")
        deps_toml = read_toml_or_empty(deps_path)
        if !isempty(p.deps)
            deps_toml[reg_ver] = Dict{String,String}(string(k) => string(v) for (k, v) in p.deps)
        else
            delete!(deps_toml, reg_ver)
        end
        if !isempty(deps_toml)
            write_toml_sorted(deps_path, deps_toml)
        else
            rm(deps_path; force=true)
        end

        # WeakDeps.toml (Julia 1.9+ registry format for package extensions) — preserve prior version blocks
        weakdeps_path = joinpath(pkg_dir, "WeakDeps.toml")
        weakdeps_toml = read_toml_or_empty(weakdeps_path)
        if !isempty(p.weakdeps)
            weakdeps_toml[reg_ver] = Dict{String,String}(string(k) => string(v) for (k, v) in p.weakdeps)
        else
            delete!(weakdeps_toml, reg_ver)
        end
        if !isempty(weakdeps_toml)
            write_toml_sorted(weakdeps_path, weakdeps_toml)
        else
            rm(weakdeps_path; force=true)
        end

        # Compat.toml (julia + core deps) and WeakCompat.toml (weakdeps) — preserve prior version blocks
        core_compat = Dict{String,Any}()
        weak_compat = Dict{String,Any}()
        for (k, v) in p.compat
            ks = string(k)
            enc = encode_compat_value(string(v))
            if ks == "julia" || haskey(p.deps, ks)
                core_compat[ks] = enc
            elseif haskey(p.weakdeps, ks)
                weak_compat[ks] = enc
            end
        end

        compat_path = joinpath(pkg_dir, "Compat.toml")
        compat_toml = read_toml_or_empty(compat_path)
        if !isempty(core_compat)
            compat_toml[reg_ver] = core_compat
        else
            delete!(compat_toml, reg_ver)
        end
        if !isempty(compat_toml)
            write_toml_sorted(compat_path, compat_toml)
        else
            rm(compat_path; force=true)
        end

        weakcompat_path = joinpath(pkg_dir, "WeakCompat.toml")
        weakcompat_toml = read_toml_or_empty(weakcompat_path)
        if !isempty(weak_compat)
            weakcompat_toml[reg_ver] = weak_compat
        else
            delete!(weakcompat_toml, reg_ver)
        end
        if !isempty(weakcompat_toml)
            write_toml_sorted(weakcompat_path, weakcompat_toml)
        else
            rm(weakcompat_path; force=true)
        end
    end

    reg_toml = Dict(
        "name" => REGISTRY_NAME,
        "uuid" => REGISTRY_UUID,
        "repo" => REGISTRY_REPO,
        "description" => REGISTRY_DESC,
        "packages" => reg_packages,
    )
    write_toml_sorted(reg_path, reg_toml)

    # Validate the entire registry parses cleanly with Julia's Pkg.Registry.RegistryInstance
    inst = Pkg.Registry.RegistryInstance(REGISTRY_DIR)
    @assert inst.name == REGISTRY_NAME
    @assert length(inst.pkgs) == length(reg_packages)
    for (_, pkg_entry) in inst.pkgs
        info = Pkg.Registry.registry_info(inst, pkg_entry)
        @assert !isempty(info.version_info) "Empty version_info for $(pkg_entry.name)"
    end
    println("Synced $(length(pkgs)) package(s): " * join(["$(p.name) v$(p.version)" for p in pkgs], ", "))
    println("Validated $(REGISTRY_NAME) ($(length(inst.pkgs)) total packages indexed cleanly).")
end

opts = parse_cli_args(ARGS)
sync!(; workspace = opts.workspace, only_repos = opts.only_repos, extra_dirs = opts.extra_dirs, prune = opts.prune)
