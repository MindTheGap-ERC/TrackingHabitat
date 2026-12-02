# How much habitat-boundary information is lost when a habitat map is downgraded?
#
# 1. Rasterize the 1945 (vintage) and modern habitat maps at a fine 10 m square cell size.
#    This is the reference ("real map") edge density.
# 2. Downgrade them by re-rasterizing the polygons directly at coarser cell sizes.
# 3. For each resolution compute edge density ED (km of habitat boundary per km² mapped area)
#    and express it as a percentage of the 10 m reference.
# 4. Fit log ED vs log cell size. The slope gives the boundary fractal dimension D = 1 - slope.
# 5. Compare with STACKER time slices at the same 250 m × 250 m cell size (the model's
#    250 m × 50 m cells are merged 1 × 5 by majority vote to make them square).
#
# Run from the TrackingHabitat folder:  julia --project=. src/SpatialEntropyCal/ResolutionEffect.jl

using GeoDataFrames, Rasters, ArchGDAL
using MAT
using CairoMakie
using DataFrames, CSV
using Statistics: median
using Printf

include("EdgeDensity.jl")

const MAPS = ["Vintage (1945)" => "data/vintage.shp",
              "Modern"         => "data/modern_individual_Project.shp"]
const BASE_CELL = 10.0                                      # m, reference ("real map") resolution
const CELLS = [10.0, 20.0, 30.0, 40.0, 50.0, 80.0, 100.0, 160.0, 250.0, 320.0, 500.0]  # m
const SHOWN_MAP = "Vintage (1945)"                          # map drawn in the top row
const SHOWN_CELLS = [10.0, 100.0, 250.0]                    # m, resolutions drawn in the top row

const MODEL_PATH = "src/Stacker/modelResults/FaciesMosaic.mat"
const COMMON_CELL = 250.0                                   # m, common resolution for model vs map

const FIG_OUT = "fig/edge_density_resolution.png"
const CSV_OUT = "results/edge_density_resolution.csv"

const HABITAT_COLORS = Dict("Hardground" => :lightblue, "Island" => :black, "Macroalgae" => :gray,
                            "Microfilm" => :red, "Reef" => :darkblue, "Sand" => :yellow,
                            "Seagrass" => :green, "Slope" => :purple)
const MAP_COLORS = Dict("Vintage (1945)" => :darkorange, "Modern" => :steelblue)

"""Rasterize polygons to square cells of size `cell` (m), returned as a matrix indexed
[x, y] with y increasing northwards. Background (no polygon) = 0. Class ids come from
`classes`, so both maps share the same coding."""
function rasterize_cellsize(gdf, cell::Real, classes)
    class_map = Dict(c => Int16(i) for (i, c) in enumerate(classes))
    ids = Int16[class_map[c] for c in gdf.Class_name]
    ras = rasterize(last, gdf; res=cell, fill=ids, missingval=Int16(0))
    M = Matrix{Int16}(replace(parent(ras), missing => Int16(0)))
    ys = collect(Rasters.lookup(ras, Y))
    ys[1] > ys[end] && (M = M[:, end:-1:1])
    return M
end

ed_km(f, d1, d2) = 1000 * edge_density(f, d1, d2)          # km per km²
pct(x) = @sprintf("%.0f%%", x)

# --- real maps: reference and downgraded (re-rasterized) -------------------------------
rows = DataFrame(map=String[], cell_m=Float64[],
                 edge_density_km_per_km2=Float64[], percent_of_reference=Float64[])
shown = Dict{Float64,Matrix{Int16}}()

gdfs = [name => GeoDataFrames.read(path) for (name, path) in MAPS]
classes = sort(unique(vcat([g.Class_name for (_, g) in gdfs]...)))

for (name, gdf) in gdfs
    ref = NaN
    for d in sort(CELLS)                                    # BASE_CELL first, sets `ref`
        f = rasterize_cellsize(gdf, d, classes)
        ed = ed_km(f, d, d)
        d == BASE_CELL && (ref = ed)
        push!(rows, (name, d, ed, 100 * ed / ref))
        name == SHOWN_MAP && d in SHOWN_CELLS && (shown[d] = f)
    end
end
sel(name) = rows[rows.map .== name, :]
ref_ed(name) = only(sel(name)[sel(name).cell_m .== BASE_CELL, :edge_density_km_per_km2])

# --- STACKER time slices (grid read from the model's own params) -----------------------
mat = matread(MODEL_PATH)
facies = mat["strata"]["facies"]                            # [x, y, t]
model_dx, model_dy = 1000 .* (mat["params"]["gridDx"], mat["params"]["gridDy"])   # km -> m
println("STACKER grid: $(size(facies, 1)) × $(size(facies, 2)) cells of $(model_dx) m × $(model_dy) m")
model_ed = Float64[]
for t in axes(facies, 3)
    s = Int16.(facies[:, :, t])
    any(!=(0), s) || continue
    c = coarsen_mode(s, round(Int, COMMON_CELL / model_dx), round(Int, COMMON_CELL / model_dy))
    push!(model_ed, ed_km(c, COMMON_CELL, COMMON_CELL))
end
m_lo, m_mid, m_hi = minimum(model_ed), median(model_ed), maximum(model_ed)
push!(rows, ("STACKER (median of $(length(model_ed)) slices)", COMMON_CELL, m_mid, NaN))

mkpath(dirname(CSV_OUT))
CSV.write(CSV_OUT, rows)

# --- summary ----------------------------------------------------------------------------
fits = Dict(name => loglog_fit(sel(name).cell_m, sel(name).edge_density_km_per_km2) for (name, _) in MAPS)
println("\nEdge density (km/km²) and % of the $(Int(BASE_CELL)) m reference:")
for (name, _) in MAPS
    r = sel(name)
    println("  $name (D = $(round(1 - fits[name][1], digits=2))): ",
            join(["$(Int(d)) m: $(round(e, digits=2)) ($(pct(p)))"
                  for (d, e, p) in zip(r.cell_m, r.edge_density_km_per_km2, r.percent_of_reference)], ", "))
end
println("  STACKER at $(Int(COMMON_CELL)) m: median $(round(m_mid, digits=2)), range $(round(m_lo, digits=2))–$(round(m_hi, digits=2))")

# --- figure -----------------------------------------------------------------------------
fig = Figure(size=(1150, 1050))
gt = fig[1, 1] = GridLayout()
gb = fig[2, 1] = GridLayout()
rowsize!(fig.layout, 1, Relative(0.5))

# top row: the same map at reference and downgraded resolutions
cmap = cgrad([HABITAT_COLORS[c] for c in classes], length(classes), categorical=true)
shown_ref = ref_ed(SHOWN_MAP)
for (i, d) in enumerate(SHOWN_CELLS)
    M = shown[d]
    ed = ed_km(M, d, d)
    label = i == 1 ? "$(Int(d)) m (reference)" : "$(Int(d)) m (downgraded)"
    ax = Axis(gt[1, i], aspect=DataAspect(), title=label, titlealign=:left,
              subtitle=@sprintf("ED = %.2f km/km²  (%s of reference)", ed, pct(100 * ed / shown_ref)),
              xlabel="km", ylabel=i == 1 ? "km" : "", xticks=0:5:15)
    xs = ((1:size(M, 1)) .- 0.5) .* d ./ 1000
    ys = ((1:size(M, 2)) .- 0.5) .* d ./ 1000
    heatmap!(ax, xs, ys, M, colormap=cmap, colorrange=(1, length(classes)), lowclip=:white)
    i > 1 && hideydecorations!(ax, grid=false)
end
Label(gt[0, 1:3], "A $SHOWN_MAP habitat map rasterized at increasing cell size",
      halign=:left, font=:bold, fontsize=16)
Legend(gt[1, 4], [PolyElement(color=HABITAT_COLORS[c]) for c in classes], classes,
       "Habitat", framevisible=false)

# bottom left: absolute edge density, reference vs downgraded
axA = Axis(gb[1, 1], xscale=log10, yscale=log10, xticks=[10, 20, 50, 100, 250, 500],
           yticks=[0.5, 1, 2, 5, 10], xlabel="Cell size (m)",
           ylabel="Edge density (km boundary per km²)",
           title="B Edge density lost by downgrading", titlealign=:left)
# bottom right: relative to reference
axB = Axis(gb[1, 2], xscale=log10, xticks=[10, 20, 50, 100, 250, 500], yticks=0:20:100,
           xlabel="Cell size (m)", ylabel="Edge density (% of 10 m reference)",
           title="C Fraction of reference edge density retained", titlealign=:left)
ylims!(axB, 0, 105)

for (name, _) in MAPS
    c = MAP_COLORS[name]
    m = sel(name)
    ref = ref_ed(name)
    D = @sprintf("%.2f", 1 - fits[name][1])

    hlines!(axA, [ref], color=(c, 0.6), linestyle=:dash, label="$name, 10 m reference")
    scatterlines!(axA, m.cell_m, m.edge_density_km_per_km2, color=c,
                  label="$name, downgraded (D = $D)")
    e250 = only(m[m.cell_m .== COMMON_CELL, :edge_density_km_per_km2])
    text!(axA, 0.95 * COMMON_CELL, 0.95 * e250, text="−$(pct(100 - 100 * e250 / ref))", color=c,
          align=(:right, :top), fontsize=13, font=:bold)

    scatterlines!(axB, m.cell_m, m.percent_of_reference, color=c)
end
hlines!(axB, [100], color=:gray, linestyle=:dash)

# STACKER range at the common cell size
rangebars!(axA, [COMMON_CELL], [m_lo], [m_hi], color=:black, whiskerwidth=8)
scatter!(axA, [COMMON_CELL], [m_mid], color=:black, marker=:rect,
         label="STACKER slices at $(Int(COMMON_CELL)) m (median, range)")
for ax in (axA, axB)
    vlines!(ax, [COMMON_CELL], color=(:gray, 0.5), linestyle=:dot)
end
text!(axB, COMMON_CELL, 96, text="STACKER\ncell size ", align=(:right, :top),
      color=:gray40, fontsize=11)

Legend(gb[2, 1:2], axA, orientation=:horizontal, nbanks=2, framevisible=false, labelsize=11)
save(FIG_OUT, fig)
println("\nSaved $FIG_OUT and $CSV_OUT")
