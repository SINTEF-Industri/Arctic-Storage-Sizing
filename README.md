# Battery and thermal storage sizing under inter-annual variability: Isfjord Radio, Svalbard

Code and input data for the paper "Energy storage sizing under uncertainty for decarbonizing off-grid Arctic energy systems" (submitted to Energy).

The station is supplied by PV, wind, a diesel generator with heat recovery and an electric boiler. A battery and a thermal energy storage (TES) are sized by a two-stage stochastic linear program: the storage capacities are chosen once, and the system is operated hourly in every year of weather and demand. The annual CO2 cap must be met in every year. The model is built with [EnergyModelsX](https://github.com/EnergyModelsX) and solved with HiGHS.

## Contents

| Path | |
|---|---|
| `src/StorageSizing.jl` | Energy system model, sizing and evaluation of a fixed design |
| `run_paper.jl` | All experiments of the paper |
| `data/parameters.yml` | Technology, cost and CO2 cap parameters |
| `data/profiles_2011_2020.csv` | Hourly input profiles |
| `figures/` | Figures from the paper shown below |

## Data

`profiles_2011_2020.csv` has one row per hour (local time, UTC+1, 29 February removed):

| Column | Unit | Source |
|---|---|---|
| `pv` | kW per kWp | Model trained on metered PV output, driven by NASA POWER irradiance |
| `wind` | kW per kW | MET Norway station SN99790 (Frost API) from September 2014, NASA POWER before, mapped onto the output distribution of the site wind-resource assessment |
| `wind_reanalysis` | kW per kW | NASA POWER, mapped as above |
| `electricity` | kW | Machine-learning model of the metered demand (weather, calendar, occupancy), 2024 level |
| `heat` | kW | Machine-learning model of the metered heat demand (weather, calendar, occupancy), 2024 level |

The paper uses the years 2015 to 2025. The years 2021 to 2025 contain metered data and are not published, so the experiments here use 2015 to 2020, and the results that depend on 2021 to 2025 (in particular 2024, the most demanding year) differ from the paper.

![Input profiles](figures/input_data_overview.png)

*Monthly means of the hourly input profiles for each weather year 2015 to 2025 (thin lines), their median (thick line) and the range across years (shaded). PV and wind are per-unit capacity factors; demand is at the 2024 level.*

## Results from the paper

![CO2-cap sweep](figures/co2_sweep.png)

*(a) Stochastic storage investment (lines) and range of the single-year optima (shaded) as the annual CO2 cap is tightened from 87.6 t (base) to 70.1 t. (b) Number of single-year designs that fail (leave demand unserved) in at least one weather year, with the largest unserved energy of one design summed over all years. Computed on 2015 to 2025.*

## Running

Julia 1.11 or later. From the repository root:

```
julia --project=. -e 'using Pkg; Pkg.instantiate()'
julia --project=. run_paper.jl
```

The results are written to `results/`:

- `designs.csv`: battery and TES capacity and total discounted cost of every sizing run,
- `annual.csv`: unserved demand and diesel use in each scenario year of every sizing run,
- `cross_year.csv`: unserved demand and diesel use when each design is operated in each year.

A single run:

```julia
using StorageSizing, HiGHS
design, per_year = size_storage(2015:2020; optimizer = HiGHS.Optimizer, wind_kw = 80, co2_scale = 0.95)
```

## License

The code is released under the MIT License (see `LICENSE`). The data in `data/` and the figures in `figures/` are released under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The profiles are derived from MET Norway station observations and NASA POWER data, which remain under their providers' terms.

## Citation

S. Adhau, L. Hellemo, D. Tommasini, S. Aunsmo, B. B. Synnevåg, M. Juel, B. R. Knudsen, "Energy storage sizing under uncertainty for decarbonizing off-grid Arctic energy systems", submitted to *Energy*, 2026.
