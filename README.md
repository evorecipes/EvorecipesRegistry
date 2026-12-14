# EvorecipesRegistry

Julia Pkg registry indexing the `github.com/evorecipes` evolutionary, phylogenetic, and phylodynamic modeling suite (`PhyloInterfaces.jl`, `Phylodynamics.jl`, `PhyloInference.jl`, and `PhyloBenchmarks.jl`).

## Usage

Add the registry once in Julia:

```julia
using Pkg
Pkg.Registry.add(url = "https://github.com/evorecipes/EvorecipesRegistry.git")
```

Then install any registered `evorecipes` package by name:

```julia
using Pkg
Pkg.add(["Phylodynamics", "PhyloInference"])
```

Or add the registry locally during development:

```julia
using Pkg
Pkg.Registry.add(RegistrySpec(path = "/path/to/EvorecipesRegistry"))
```

## Refreshing entries

Run after bumping package versions or committing changes across sibling repositories. `sync_registry.jl` merges new versions into existing `Versions.toml`, `Deps.toml`, `WeakDeps.toml`, `Compat.toml`, and `WeakCompat.toml` files so older releases remain resolvable, and preserves packages not present in the local workspace unless `--prune` is passed:

```bash
# Sync all public sibling packages in the parent workspace
julia scripts/sync_registry.jl

# Sync specific packages and/or extra local checkouts outside the parent workspace
julia scripts/sync_registry.jl /path/to/evorecipes --extra=/path/to/PhyloInference.jl

# Sync specific packages only
julia scripts/sync_registry.jl --only=PhyloInterfaces.jl,Phylodynamics.jl
```
