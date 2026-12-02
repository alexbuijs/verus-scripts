#!/bin/bash
source $(dirname $BASH_SOURCE)/verus.sh

# Parse arguments
NO_CONVERSION=false
APPROXIMATE_CONVERSION=false
while [[ $# -gt 0 ]]; do
  case "$1" in
    -n) NO_CONVERSION=true; shift ;;
    -a) APPROXIMATE_CONVERSION=true; shift ;;
    *) shift ;;
  esac
done

# Format function
format() {
  local type=$1
  local value=$2
  case "$type" in
    euro)        printf "€%'.2f" "$value" ;;
    bigeuro)     printf "€%'.0f" "$value" ;;
    usd)         printf "\$%'.2f" "$value" ;;
    smallnumber) printf "%.1f" "$value" ;;
    largenumber) printf "%'.9g" "$value" ;;
  esac
}

# jq prints small numbers in scientific notation (0.000003 becomes 3e-06),
# which GNU bc can't read. Rewrite those in plain decimal notation.
decimal() {
  if [[ $1 == *[eE]* ]]; then
    LC_ALL=C printf '%.12f' "$1"
  else
    echo "$1"
  fi
}

# Get VRSC prices from CoinGecko
get_coingecko_prices() {
  local response=$(curl -s "$COINGECKO_URL")

  if ! echo "$response" | jq -e . >/dev/null 2>&1; then
    echo "Error: Invalid response from CoinGecko" >&2
    return 1
  fi

  local eur=$(echo "$response" | jq -r '."verus-coin".eur')
  local usd=$(echo "$response" | jq -r '."verus-coin".usd')

  if [[ "$eur" == "null" || "$usd" == "null" ]]; then
    echo "Error: Could not parse CoinGecko prices" >&2
    return 1
  fi

  echo "$eur $usd"
}

# Querying Verus CLI
info=$(_verus_info)
mining_info=$(verus getmininginfo)
addresses=$(verus listaddressgroupings)
block_subsidy=$(verus getblocksubsidy)
balance=$(verus getbalance)

# Parsing Verus CLI responses
version=$(echo "$info" | jq -r '.VRSCversion')
local_blocks=$(echo "$mining_info" | jq -r '.blocks')
staking_enabled=$(echo "$mining_info" | jq -r '.staking')
connections=$(echo "$info" | jq -r '.connections')
chain=$(echo "$mining_info" | jq -r '.chain')
address=$(echo "$addresses" | jq -r '.[] | map(select(.[1] > 0.1)) | select(length > 0) | map("\(.[0]) (\(.[1] | floor))") | join("\n- ")')
current_reward=$(decimal "$(echo "$block_subsidy" | jq -r '.miner')")
block_fee=$(decimal "$(echo "$mining_info" | jq -r '.averageblockfees')")
staking_supply=$(decimal "$(echo "$mining_info" | jq -r '.stakingsupply')")

# Querying price data
eur_per_vrsc=0
usd_per_vrsc=0

if [[ "$NO_CONVERSION" == false ]]; then
  if [[ "$APPROXIMATE_CONVERSION" == true ]]; then
    # Use CoinGecko for approximate conversion (free, no API key needed)
    prices=$(get_coingecko_prices)
    if [[ $? -eq 0 ]]; then
      eur_per_vrsc=$(echo "$prices" | cut -d' ' -f1)
      usd_per_vrsc=$(echo "$prices" | cut -d' ' -f2)
    fi
  else
    # Use CoinMarketCap for accurate conversion (requires API key)
    if [[ -n "$CMC_API_KEY" ]]; then
      cmc=$(curl -s -H "X-CMC_PRO_API_KEY: $CMC_API_KEY" -d "symbol=VRSC&convert=EUR" -G "$CMC_URL")
      eur_per_vrsc=$(echo "$cmc" | jq -r '.data.VRSC[0].quote.EUR.price')
      cmc_usd=$(curl -s -H "X-CMC_PRO_API_KEY: $CMC_API_KEY" -d "symbol=VRSC" -G "$CMC_URL")
      usd_per_vrsc=$(echo "$cmc_usd" | jq -r '.data.VRSC[0].quote.USD.price')
    else
      # Fall back to CoinGecko if no API key
      prices=$(get_coingecko_prices)
      if [[ $? -eq 0 ]]; then
        eur_per_vrsc=$(echo "$prices" | cut -d' ' -f1)
        usd_per_vrsc=$(echo "$prices" | cut -d' ' -f2)
      fi
    fi
  fi
fi
eur_per_vrsc=$(decimal "$eur_per_vrsc")

# Calculations
balance_in_eur=$(echo "$balance * $eur_per_vrsc" | bc -l)
eur_per_reward=$(echo "$current_reward * $eur_per_vrsc" | bc -l)
expected_vrsc_per_day=$(echo "$balance * ($current_reward + $block_fee) * 720 / $staking_supply" | bc -l)
expected_days_per_reward=$(echo "$current_reward / $expected_vrsc_per_day" | bc -l)
expected_vrsc_per_year=$(echo "$expected_vrsc_per_day * 365" | bc -l)
expected_yearly_roi=$(echo "$expected_vrsc_per_year * 100 / $balance" | bc -l)
expected_eur_per_year=$(echo "$expected_vrsc_per_year * $eur_per_vrsc" | bc -l)

remote_blocks=$(_verus_remote_blocks)

# Output
echo "Version: $version"
echo "Current block: $local_blocks"
if [[ "$local_blocks" == "$remote_blocks" ]]; then
  echo "Up-to-date: yes"
else
  echo "Up-to-date: no (remote blocks: $remote_blocks)"
fi
echo "Staking enabled: $staking_enabled ($connections connections, chain: $chain)"
echo -e "Addresses:\n- $address"
echo "Current price: $(format euro "$eur_per_vrsc") ($(format usd "$usd_per_vrsc"))"
echo "Current balance: $(format largenumber "$balance") \$VRSC ($(format bigeuro "$balance_in_eur"))"
echo "Expected reward: $(format smallnumber "$current_reward") \$VRSC every $(format smallnumber "$expected_days_per_reward") days ($(format euro "$eur_per_reward"))"
echo "Expected yearly ROI: $(format smallnumber "$expected_yearly_roi")% ($(format bigeuro "$expected_eur_per_year"))"
