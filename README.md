# LEAD 2024 (EEP Estimate)

**An updated Low-Income Energy Affordability dataset using 2020–2024 ACS PUMS microdata**

---

## Overview

The U.S. Department of Energy's [Low-Income Energy Affordability Data (LEAD)](https://www.energy.gov/scep/low-income-energy-affordability-data-lead-tool) is the primary national dataset for tract-level energy burden analysis. The most recent public release uses 2018–2022 ACS 5-year PUMS data.

The **2020–2024 ACS 5-year PUMS was released March 5, 2026** — the same microdata DOE uses to build LEAD. This repository processes that new data to produce a "LEAD 2024 (EEP Estimate)" that captures real changes in energy costs, income, and housing stock rather than projecting forward from 2022.

**Key improvement:** Gas and other fuel costs (GASP, FULP) come directly from 2024 survey respondents rather than being held constant at 2022 levels. This is the most significant gap in EEP's existing projection methodology.

> **Important:** This is an independent research estimate using a simplified methodology (see below), not an official DOE release. It is branded "LEAD 2024 (EEP Estimate)" to be clear about its source and limitations.

---

## What This Dataset Provides

- **National coverage:** Census-tract-level estimates for all 50 states + DC + Puerto Rico
- **Schema:** Identical to official DOE LEAD — same columns, cohort categories, and units; drop-in compatible with downstream tools
- **Reference year:** 2024 (2020–2024 ACS 5-year data; survey years 2021–2024 used)
- **Updates:** Electricity costs, gas costs, other fuel costs, and household income from actual survey data
- **Output location:** `Cleaned_Data/doe/lead_eep_2024/[state]-census_tract-lead-2024.csv`

---

## Methodology

### Approach: PUMS Direct Update

Three approaches were evaluated:

| Option | Description | Selected? |
|--------|-------------|-----------|
| A: Full IPF Rebuild | Replicate DOE's exact methodology (Iterative Proportional Fitting + utility calibration) | No — 3-6 months; DOE likely releases own 2024 LEAD by 2026-2028 |
| B: Enhanced Projection | Add gas projections via EIA 176 to current approach | No — still uniform multipliers; no structural change capture |
| **C: PUMS Direct Update** | Compute PUMA-level averages from 2024 PUMS, allocate to tracts via ACS marginals | **Yes** |

**Why Option C:** Best balance of accuracy and feasibility. Uses real 2024 survey data for all fuel types (electricity, gas, other fuels). Inherently captures structural changes in housing stock, fuel mix, and demographics. Implementable in 4–6 weeks.

### Workflow (Scripts 01–07)

```
01_collect_pums.R               Download 2020-2024 PUMS household files (~5-10 GB)
        ↓
02_process_pums_energy.R        Compute PUMA-level cohort summaries (52 state CSVs)
        ↓
03_collect_acs_tract_marginals.R  Pull ACS tract-level marginals (B25003, B25024, B25040, B25034, C17002)
        ↓
04_pums_to_tract_allocation.R   Allocate PUMA summaries to tracts via marginal weighting
        ↓
05_assemble_national_dataset.R  Combine state files; match DOE LEAD schema exactly
        ↓
06_validation.R                 Compare vs. 2022 DOE LEAD + ACS aggregate benchmarks
        ↓
07_methodology_comparison.R     Document IPF vs. PUMS Direct trade-offs
```

### Cohort Dimensions

Matching DOE LEAD cohort structure:

| Dimension | Variable | Categories |
|-----------|----------|------------|
| Tenure | TEN | OWN, RENT |
| Building type | BLD | 1 detached, 1 attached, 2-4, 5-9, 10-19, 20-49, 50+, mobile, other |
| Heating fuel | HFL | Utility gas, bottled/LP gas, electricity, fuel oil, coal, wood, solar, other, none |
| Year built | YBL | 2010+, 2000-09, 1980-99, 1960-79, 1940-59, <1940 |
| FPL bracket | POVPIP | 0-100%, 100-150%, 150-200%, 200-400%, 400%+ |

### PUMA-to-Tract Allocation

For each census tract in a PUMA:
1. Pull tract-level marginal distributions from ACS published tables (share of units by tenure, building type, heating fuel, year built, income bracket)
2. Weight PUMA cohort averages by the tract's marginal distributions
3. Assign tract-level cost and income estimates

This is simpler than DOE's full IPF but captures tract-level variation in housing stock composition and demographic mix.

---

## Known Limitations

1. **No utility-level calibration:** DOE LEAD calibrates electricity costs to EIA 861 billing data. This dataset uses PUMS self-reported costs.
2. **Independence assumption:** Tract allocation uses marginal distributions independently — cross-cohort interactions are not captured.
3. **4-year sample:** Survey year 2020 records are dropped for PUMA vintage consistency, reducing sample size ~20%.
4. **Self-reported costs:** Subject to recall and estimation bias.
5. **Not for regulatory use:** Research estimate only.

---

## Requirements

- R ≥ 4.1
- Packages: `tidyverse`, `janitor`, `tidycensus`
- Census API key (free): https://api.census.gov/data/key_signup.html — set as `CENSUS_API_KEY` environment variable
- Disk space: ~8 GB for raw PUMS files; ~500 MB for cleaned outputs

### Setup

```r
# Install required packages
install.packages(c("tidyverse", "janitor", "tidycensus"))

# Set Census API key in .Renviron
usethis::edit_r_environ()
# Add: CENSUS_API_KEY='your_key_here'
```

### Data Directory Setup (External Users)

If you are running this outside the EEP workspace, create the following directories and update the paths in each script:

```
your_project_root/
├── Data/us_census/pums/2024_5yr/     # Raw PUMS files (written by 01_collect_pums.R)
├── Data/us_census/acs/               # ACS tract marginals (written by 03_collect_acs_tract_marginals.R)
├── Cleaned_Data/us_census/pums/      # PUMA summaries (written by 02_process_pums_energy.R)
├── Cleaned_Data/doe/lead_eep_2024/   # Final estimates (written by 05_assemble_national_dataset.R)
└── Cleaned_Data/doe/lead/            # 2022 DOE LEAD for validation (download separately)
```

---

## Comparison: EEP LEAD 2024 vs. DOE LEAD 2022

| | DOE LEAD 2022 | EEP LEAD 2024 (this dataset) |
|---|---|---|
| Reference year | 2022 | 2024 |
| Electricity costs | EIA 861 calibrated | PUMS self-reported |
| Gas costs | PUMS 2018-2022 | PUMS 2021-2024 |
| Other fuel costs | PUMS 2018-2022 | PUMS 2021-2024 |
| Income | PUMS 2018-2022 | PUMS 2021-2024 |
| Methodology | Full IPF + utility calibration | PUMS Direct Update + marginal allocation |
| Utility-level calibration | Yes | No |
| Release timeline | ~2-4 years after survey | ~1 month after PUMS release |

---

## Citing This Dataset

Energy Equity Project (2026). *LEAD 2024 (EEP Estimate): Updated Low-Income Energy Affordability Data Using 2020–2024 ACS PUMS.* GitHub: Energy-Equity-Project/eep-lead-updated-2024-est.

Data produced using U.S. Census Bureau 2020–2024 ACS 5-year PUMS microdata. This dataset is not affiliated with or endorsed by the U.S. Department of Energy.

---

## Monitoring DOE's Official Release

DOE is expected to release an official LEAD update using 2020–2024 PUMS data (likely 2026–2028). When released:
- Download and process via `eep-pipeline-core/processors/doe-lead_processor.R`
- Compare against this EEP estimate (`outputs/07_methodology_comparison.md`)
- Switch to official DOE data for production use; publish comparison as a methodological contribution

---

*Contact: Energy Equity Project — energyequityproject.org*
