# Experiments of the paper on the published years 2015-2020. From the repository root:
#     julia --project=. run_paper.jl
# Writes results/designs.csv, results/annual.csv and results/cross_year.csv.

using StorageSizing
using HiGHS
using JuMP
using CSV
using DataFrames

const OPTIMIZER = optimizer_with_attributes(HiGHS.Optimizer, "solver" => "ipm", "run_crossover" => "off")
const YEARS = 2015:2020

mkpath("results")
designs, annual, cross_year = DataFrame(), DataFrame(), DataFrame()

function design!(case, years; kw...)
    design, per_year = size_storage(collect(years); optimizer = OPTIMIZER, kw...)
    push!(designs, (; case, years = "$(first(years))-$(last(years))", design...))
    append!(annual, [(; case, r...) for r in per_year])
    CSV.write("results/designs.csv", designs)
    CSV.write("results/annual.csv", annual)
    return design
end

function cross_year!(case, named_designs; kw...)
    for (name, design) in named_designs, y in YEARS
        push!(cross_year, (; case, design = name, evaluate_design(design, y; optimizer = OPTIMIZER, kw...)...))
    end
    CSV.write("results/cross_year.csv", cross_year)
end

# Single-year and stochastic designs, and each design operated in every year, per CO2 cap.
for scale in (1.0, 0.975, 0.95, 0.925, 0.9, 0.85, 0.8)
    case = "co2_$(round(Int, 1000scale))"
    single = ["single_$y" => design!("$(case)_single_$y", [y]; co2_scale = scale) for y in YEARS]
    stochastic = "stochastic" => design!("$(case)_stochastic", YEARS; co2_scale = scale)
    cross_year!(case, [single; stochastic]; co2_scale = scale)
end

# Stochastic designs over expanding scenario sets.
for last_year in YEARS[1:end-1]
    design!("expanding", first(YEARS):last_year)
end

for wind_kw in (40, 60, 70, 100, 120, 160)
    design!("wind_$(wind_kw)kW", YEARS; wind_kw)
end

# One assumption changed at a time.
function changed(f)
    params = read_parameters()
    f(params)
    return (; params)
end

for scale in (1.0, 0.95), loss in (0.001, 0.01, 0.02)
    design!("co2_$(round(Int, 1000scale))_tes_loss_$loss", YEARS; co2_scale = scale,
        changed(p -> p["tes"]["heat_loss_per_hour"] = loss)...)
end

design!("diesel_1.20", YEARS; changed(p -> p["diesel"]["price_eur_per_l"] = 1.20)...)
design!("diesel_2.40", YEARS; changed(p -> p["diesel"]["price_eur_per_l"] = 2.40)...)
design!("battery_capex_x1.3", YEARS; changed(p -> p["battery"]["capex_eur_per_kwh"] *= 1.3)...)
design!("tes_capex_x3", YEARS; changed(p -> p["tes"]["capex_eur_per_kwh"] *= 3)...)
design!("demand_2022", YEARS; demand_scale = (477 / 379, 201 / 166))
design!("wind_reanalysis_timing", YEARS; wind_column = :wind_reanalysis)
design!("wind_off_may_aug", YEARS; wind_months_off = 5:8)
