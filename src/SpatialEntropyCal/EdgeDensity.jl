# Resolution-aware habitat-boundary metrics for categorical maps.
# Pure functions only (no top-level side effects), so this file can be included anywhere.
#
# Convention: dimension 1 of the matrix has cell size d1, dimension 2 has cell size d2.
# `background` cells (e.g. 0 = no data / no deposition) are ignored: pairs touching
# background are not counted, so coastlines/map edges do not add boundary length.

"""
    edge_counts(f; background=0) -> (e1, e2, p1, p2, ncell)

Unlike-neighbour pairs along dim 1 (`e1`) and dim 2 (`e2`), the total number of
valid (non-background) neighbour pairs along each dimension (`p1`, `p2`) and the
number of valid cells (`ncell`).
"""
function edge_counts(f::AbstractMatrix; background=0)
    n1, n2 = size(f)
    e1 = e2 = p1 = p2 = ncell = 0
    @inbounds for j in 1:n2, i in 1:n1
        a = f[i, j]
        a == background && continue
        ncell += 1
        if i < n1
            b = f[i+1, j]
            if b != background
                p1 += 1
                b != a && (e1 += 1)
            end
        end
        if j < n2
            b = f[i, j+1]
            if b != background
                p2 += 1
                b != a && (e2 += 1)
            end
        end
    end
    return e1, e2, p1, p2, ncell
end

"""
    edge_density(f, d1, d2; background=0)

Habitat-boundary length per unit mapped area, in units of 1/(unit of d1, d2).
An unlike pair along dim 1 shares an edge of length `d2`, and one along dim 2
shares an edge of length `d1`. Handles non-square cells.
With d in metres, multiply by 1000 to get km of boundary per km².
"""
function edge_density(f::AbstractMatrix, d1::Real, d2::Real; background=0)
    e1, e2, _, _, ncell = edge_counts(f; background)
    ncell == 0 && return NaN
    return (e1 * d2 + e2 * d1) / (ncell * d1 * d2)
end

"""
    edge_fraction(f; background=0)

Fraction of valid neighbour pairs that are unlike. This is the old "spatial entropy"
(`cal_spt_entropy(f, true)`). It is in cell units, so it depends on resolution.
"""
function edge_fraction(f::AbstractMatrix; background=0)
    e1, e2, p1, p2, _ = edge_counts(f; background)
    p1 + p2 == 0 && return NaN
    return (e1 + e2) / (p1 + p2)
end

"""
    coarsen_mode(f, k1, k2; background=0)

Degrade a categorical map by majority (mode) filter over non-overlapping k1×k2 blocks.
A block becomes `background` if more than half its cells are background; otherwise it
takes the most frequent non-background class (ties -> smallest class id).
Trailing rows/columns that do not fill a whole block are dropped.
"""
function coarsen_mode(f::AbstractMatrix{T}, k1::Int, k2::Int; background=zero(T)) where {T}
    (k1 == 1 && k2 == 1) && return copy(f)
    m1, m2 = size(f, 1) ÷ k1, size(f, 2) ÷ k2
    out = fill(T(background), m1, m2)
    counts = Dict{T,Int}()
    @inbounds for J in 1:m2, I in 1:m1
        empty!(counts)
        nbg = 0
        for j in (J-1)*k2+1:J*k2, i in (I-1)*k1+1:I*k1
            v = f[i, j]
            if v == background
                nbg += 1
            else
                counts[v] = get(counts, v, 0) + 1
            end
        end
        2nbg > k1 * k2 && continue
        best, bestn = T(background), 0
        for (v, n) in counts
            if n > bestn || (n == bestn && v < best)
                best, bestn = v, n
            end
        end
        out[I, J] = best
    end
    return out
end

"""
    loglog_fit(x, y) -> (slope, intercept)

Least-squares fit of log10(y) = intercept + slope * log10(x), skipping non-finite values.
For edge density ED ∝ d^(1-D), the boundary fractal dimension is D = 1 - slope.
"""
function loglog_fit(x::AbstractVector, y::AbstractVector)
    ok = [isfinite(a) && isfinite(b) && a > 0 && b > 0 for (a, b) in zip(x, y)]
    lx, ly = log10.(x[ok]), log10.(y[ok])
    mx, my = sum(lx) / length(lx), sum(ly) / length(ly)
    slope = sum((lx .- mx) .* (ly .- my)) / sum((lx .- mx) .^ 2)
    return slope, my - slope * mx
end
