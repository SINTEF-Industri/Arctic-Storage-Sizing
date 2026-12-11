"""
Battery and thermal storage sizing for the Isfjord Radio energy system.

Each year of weather and demand is one operational scenario of a two-stage stochastic
linear program: the storage capacities are chosen once (first stage) and the system is
operated hourly in every scenario (second stage). The annual CO2 cap must hold in every year.
"""
module StorageSizing

using CSV
using DataFrames
using JuMP
using TimeStruct
using YAML
using EnergyModelsBase
using EnergyModelsHeat
using EnergyModelsInvestments
using EnergyModelsRenewableProducers

const EMB = EnergyModelsBase
const EMR = EnergyModelsRenewableProducers

export read_parameters, read_profiles, size_storage, evaluate_design

const DATA_DIR = joinpath(@__DIR__, "..", "data")
const HOURS = 8760
const DEMANDS = ("PowerDemand", "HeatDemand")

read_parameters() = YAML.load_file(joinpath(DATA_DIR, "parameters.yml"))
read_profiles() = CSV.read(joinpath(DATA_DIR, "profiles_2011_2020.csv"), DataFrame)

function scenario_profile(profiles, years, column; scale = 1.0, months_off = Int[])
    return ScenarioProfile(map(years) do y
        rows = profiles[profiles.year .== y, :]
        v = scale .* Float64.(rows[!, column])
        v[in.(rows.month, Ref(months_off))] .= 0
        OperationalProfile(v)
    end)
end

"""
    build_case(params, profiles, years; wind_kw, design, co2_scale, wind_column, demand_scale, wind_months_off)

Energy system with one operational scenario per year in `years`. Without `design`, the battery
and TES energy capacities are investment variables; with `design = (battery_kwh, tes_kwh)` they
are fixed and only the operation is optimized.
"""
function build_case(params, profiles, years;
        wind_kw, design = nothing, co2_scale = 1.0, wind_column = :wind,
        demand_scale = (1.0, 1.0), wind_months_off = Int[])
    p = params
    fixed(x) = FixedProfile(x)
    zero = FixedProfile(0)
    profile(column; kw...) = scenario_profile(profiles, years, column; kw...)

    power = ResourceCarrier("Power", 0.0)
    heat = ResourceCarrier("Heat", 0.0)
    diesel = ResourceCarrier("Diesel", p["diesel"]["co2_kg_per_l"])
    co2 = ResourceEmit("CO2", 1.0)

    T = TwoLevel(1, p["horizon_years"], OperationalScenarios(length(years), SimpleTimes(HOURS, 1));
        op_per_strat = HOURS)

    invest = isnothing(design)
    level(i) = StorCap(fixed(invest ? 0.0 : design[i]))
    investment(s) = invest ? [EMB.StorageInvData(level = NoStartInvData(
        fixed(s["capex_eur_per_kwh"]), fixed(s["max_kwh"]),
        ContinuousInvestment(zero, fixed(s["max_kwh"])), RollingLife(fixed(s["lifetime_years"]))))] : Data[]
    penalty(deficit, surplus = 0.0) = Dict(:deficit => fixed(deficit), :surplus => fixed(surplus))
    unserved = p["unserved_penalty_eur_per_kwh"]
    bat, tes, gen = p["battery"], p["tes"], p["generator"]

    nodes = EMB.Node[
        NonDisRES("PV", fixed(p["pv_kwp"]), profile(:pv), zero, zero, Dict(power => 1)),
        NonDisRES("Wind", fixed(wind_kw), profile(wind_column; months_off = wind_months_off), zero, zero,
            Dict(power => 1)),
        RefSource("DieselSupply", fixed(1e12), fixed(p["diesel"]["price_eur_per_l"]), zero,
            Dict(diesel => 1), Data[]),
        RefNetworkNode("Generator", fixed(gen["capacity_kw"]), zero, zero,
            Dict(diesel => gen["litres_per_kwh"]), Dict(power => 1, heat => gen["heat_per_kwh"]),
            Data[EmissionsEnergy()]),
        RefNetworkNode("Boiler", fixed(p["boiler_kw"]), zero, zero, Dict(power => 1), Dict(heat => 1), Data[]),
        EMR.Battery{CyclicStrategic}("Battery", StorCap(fixed(bat["power_kw"])), level(1),
            StorCap(fixed(bat["power_kw"])), power, Dict(power => bat["charge_efficiency"]),
            Dict(power => bat["discharge_efficiency"]), EMR.InfLife(), investment(bat)),
        ThermalEnergyStorage{CyclicRepresentative}("TES", StorCap(fixed(tes["power_kw"])), level(2),
            StorCap(fixed(tes["power_kw"])), heat, tes["heat_loss_per_hour"], Dict(heat => 1),
            Dict(heat => 1), investment(tes)),
        RefSink("PowerDemand", profile(:electricity; scale = demand_scale[1]), penalty(unserved),
            Dict(power => 1)),
        RefSink("HeatDemand", profile(:heat; scale = demand_scale[2]), penalty(unserved), Dict(heat => 1)),
        # Excess generator heat that cannot be used or stored.
        RefSink("HeatDump", zero, penalty(0.0, p["heat_dump_cost_eur_per_kwh"]), Dict(heat => 1)),
    ]

    by_id = Dict(n.id => n for n in nodes)
    links = [Direct("$a-$b", by_id[a], by_id[b]) for (a, b) in [
        "PV" => "PowerDemand", "Wind" => "PowerDemand", "Generator" => "PowerDemand", "Battery" => "PowerDemand",
        "PV" => "Battery", "Wind" => "Battery", "Generator" => "Battery",
        "PV" => "Boiler", "Wind" => "Boiler", "Generator" => "Boiler", "Battery" => "Boiler",
        "DieselSupply" => "Generator",
        "Generator" => "HeatDemand", "Boiler" => "HeatDemand", "TES" => "HeatDemand",
        "Generator" => "TES", "Boiler" => "TES",
        "Generator" => "HeatDump", "TES" => "HeatDump",
    ]]

    limit = Dict(co2 => fixed(co2_scale * p["co2_limit_kg_per_year"]))
    price = Dict(co2 => zero)
    model = invest ? EMB.InvestmentModel(limit, price, co2, p["discount_rate"]) :
        OperationalModel(limit, price, co2)
    case = Dict(:nodes => nodes, :links => links, :products => [power, heat, diesel, co2], :T => T)
    return case, model
end

node(case, id) = case[:nodes][findfirst(n -> n.id == id, case[:nodes])]

# EnergyModelsBase caps the probability-weighted emissions; this caps the emissions of every year.
function add_annual_co2_cap!(m, case, model)
    co2 = EMB.co2_instance(model)
    for t_inv in strategic_periods(case[:T]), osc in TimeStruct.opscenarios(t_inv)
        @constraint(m, sum(m[:emissions_total][t, co2] * EMB.scale_op_sp(t_inv, t) / TimeStruct.probability(t)
            for t in osc) <= EMB.emission_limit(model, co2, t_inv))
    end
end

function solve!(m, optimizer)
    set_optimizer(m, optimizer)
    set_silent(m)
    optimize!(m)
    is_solved_and_feasible(m) || error("solver stopped with status $(termination_status(m))")
    return m
end

# Unserved demand and diesel use in each year.
function annual_results(m, case, years)
    t_inv = first(strategic_periods(case[:T]))
    supply = node(case, "DieselSupply")
    return [(year = y,
             unserved_kwh = sum(value(m[:sink_deficit][node(case, d), t]) for d in DEMANDS, t in osc),
             diesel_l = sum(value(m[:cap_use][supply, t]) for t in osc))
            for (y, osc) in zip(years, TimeStruct.opscenarios(t_inv))]
end

"""
    size_storage(years; optimizer, params, profiles, annual_cap = true, kw...)

Cost-optimal battery and TES capacities over the scenario years `years`. Returns the design
`(battery_kwh, tes_kwh, cost_eur)` and the unserved demand and diesel use of each year.
With `annual_cap = false` only the expected emissions are capped. Other keywords go to `build_case`.
"""
function size_storage(years; optimizer, params = read_parameters(), profiles = read_profiles(),
        annual_cap = true, wind_kw = 80, kw...)
    case, model = build_case(params, profiles, years; wind_kw, kw...)
    m = create_model(case, model)
    annual_cap && add_annual_co2_cap!(m, case, model)
    solve!(m, optimizer)
    t_inv = first(strategic_periods(case[:T]))
    design = (battery_kwh = value(m[:stor_level_add][node(case, "Battery"), t_inv]),
              tes_kwh = value(m[:stor_level_add][node(case, "TES"), t_inv]),
              cost_eur = -objective_value(m))
    return design, annual_results(m, case, years)
end

"""
    evaluate_design(design, year; optimizer, params, profiles, kw...)

Operate the fixed storage `design` in `year`; returns its unserved demand and diesel use.
"""
function evaluate_design(design, year; optimizer, params = read_parameters(), profiles = read_profiles(),
        wind_kw = 80, kw...)
    case, model = build_case(params, profiles, [year];
        wind_kw, design = (design.battery_kwh, design.tes_kwh), kw...)
    m = solve!(create_model(case, model), optimizer)
    return only(annual_results(m, case, [year]))
end

end