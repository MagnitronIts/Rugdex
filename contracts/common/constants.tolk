tolk 1.5

// Base units (9 decimals for both native TON and launched Jettons)
const ONE_TON = 1000000000
const ONE_TOKEN = 1000000000
const TOTAL_SUPPLY = 1000000000000000000 // 1,000,000,000 * 10^9

// Fixed-point precision & basis-point constants
const BPS_DENOM = 10000
const AMM_FEE_BPS = 100 // 1% AMM fee retained in pool
const SELL_FORFEIT_BPS = 3000 // 30% token forfeiture on closed/breach sell
const GRAD_FEE_BPS = 500 // 5% TON graduation fee -> treasury
const REWARD_SCALE = 1000000000000000000000000 // 10^24 scaling for per-token rewards
const REWARD_DUST = ONE_TOKEN // Sweep reward remnants below one whole token

// Tier identifiers
const TIER_LITE = 0
const TIER_MAX = 1
const TIER_PRO = 2
const TIER_TEST = 3

// Pool phase states
const PHASE_LOCKED = 0
const PHASE_OPEN = 1
const PHASE_CLOSED = 2
const PHASE_GRADUATING = 3
const PHASE_GRADUATED = 4

// Fixed-TON tier thresholds (1:1 TON equivalent of rugdexsim.html)
const LITE_OPEN_MC = 200 * ONE_TON
const LITE_SEED_MIN = 50 * ONE_TON
const LITE_SEED_MAX = 50 * ONE_TON
const LITE_HOLD_SEC = 600 // 2 ticks * 300s
const LITE_GRAD_MC = 20000 * ONE_TON

const MAX_OPEN_MC = 4000 * ONE_TON
const MAX_SEED_MIN = 500 * ONE_TON
const MAX_SEED_MAX = 2000 * ONE_TON
const MAX_HOLD_SEC = 1800 // 6 ticks * 300s
const MAX_GRAD_MC = 150000 * ONE_TON

const PRO_OPEN_MC = 1000 * ONE_TON
const PRO_SEED_MIN = 250 * ONE_TON
const PRO_SEED_MAX = 250 * ONE_TON
const PRO_HOLD_SEC = 3600 // 12 ticks * 300s
const PRO_GRAD_MC = 60000 * ONE_TON

// Testnet profile scales Standard seed, opening, floor, and graduation values down.
const TEST_OPEN_MC = LITE_OPEN_MC / 100
const TEST_SEED_MIN = LITE_SEED_MIN / 100
const TEST_SEED_MAX = LITE_SEED_MAX / 100
const TEST_HOLD_SEC = 120
const TEST_GRAD_MC = 200 * ONE_TON

// Minimum dust trade & gas isolation reserves
const MIN_BUY_TON = 100000000 // 0.1 TON
const MIN_SELL_TOKENS = ONE_TOKEN // 1 token
const POOL_STORAGE_RESERVE = 150000000 // 0.15 TON
const GRADUATION_GAS_RESERVE = 2000000000 // 2.0 TON
const BUY_EXECUTION_GAS = 250000000 // 0.25 TON
const SELL_EXECUTION_GAS = 250000000 // 0.25 TON
const WALLET_TRANSFER_GAS = 120000000 // 0.12 TON
const CLAIM_EXECUTION_GAS = 200000000 // 0.20 TON
const LAUNCH_DEPLOY_GAS = 1200000000 // 1.20 TON
const DEDUST_CREATE_GAS = 250000000 // 0.25 TON
const DEDUST_NATIVE_DEP_GAS = 350000000 // 0.35 TON
const DEDUST_JETTON_DEP_TON = 500000000 // 0.50 TON
const DEDUST_JETTON_DEP_FWD = 400000000 // 0.40 TON
const BURN_TX_GAS = 150000000 // 0.15 TON

// TON basechain dead address (EQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAM9c)
const DEAD_ADDRESS = address("0:0000000000000000000000000000000000000000000000000000000000000000")
const TEST_TON_WITHDRAWAL_ADDRESS = address("0:0c868a906122ae20a74433fffc0fe6ae7779227510bd431e354ab8aaf0028222")
const WORKCHAIN_BASE = BASECHAIN
