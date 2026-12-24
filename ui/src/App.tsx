import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { Buffer } from "buffer";
import {
  Address,
  beginCell,
  Cell,
  contractAddress,
  fromNano,
  storeStateInit,
  toNano,
} from "@ton/core";
import {
  TonConnectButton,
  useTonConnectUI,
  useTonWallet,
} from "@tonconnect/ui-react";

const POOL_ADDRESS = Address.parse(
  "kQAvjr6WJCm6bUIrlqd5mXNpFIoi9hyu0dn0m-y_PEPBimgX",
);
const MINTER_ADDRESS = Address.parse(
  "kQDqEVtx4mXRKdrvYPmcnKVX1t1KdrN674aXQzn9y3JwnFoW",
);
const FACTORY_ADDRESS = Address.parse(
  "kQDd_G76cHJi0c0jcLv5lJGBsJp3qOikJBJxQ3GKTxhsMLUw",
);
const PREVIOUS_FACTORY_ADDRESS = Address.parse(
  "kQBuxqKAEygxRQ3fyHpVfV_tFX9Bjzyr39tq_7nwDQ-qP-E2",
);
const LEGACY_FACTORY_ADDRESS = Address.parse(
  "kQCcTi-95b-WmdlCkH_OAzabmt2mYx2Yr7YwoKP4Kf_iwsDZ",
);
const OLDER_FACTORY_ADDRESS = Address.parse(
  "kQCMm8_wWpPGMrg0GYDLpQeyGh_wBaxL5aWW4IsTnxWOPzHM",
);
const TOKEN_FACTORY_ADDRESSES = [FACTORY_ADDRESS];
const TEST_TON_WITHDRAWAL_ADDRESS = "0QAMhoqQYSKuIKdEM__8D-aud3kidRC9Qx41Sriq8AKCIpWV";
const TEST_TON_WITHDRAWAL_WALLET = Address.parse(TEST_TON_WITHDRAWAL_ADDRESS);
const TESTNET_CHAIN = "-3";
const BUY_GAS = toNano("0.25");
const SELL_GAS = toNano("0.4");
const CLAIM_GAS = toNano("0.25");
const POOL_ACTION_GAS = toNano("0.5");
const WALLET_TRANSFER_GAS = toNano("0.2");
const MAX_BUY = 1;
const TOTAL_SUPPLY = 1_000_000_000n * 1_000_000_000n;
const GRADUATION_THRESHOLDS = [
  toNano("20000"),
  toNano("150000"),
  toNano("60000"),
  toNano("200"),
];
const LAUNCH_SEED_RANGES: Record<number, readonly [bigint, bigint]> = {
  0: [toNano("50"), toNano("50")],
  1: [toNano("500"), toNano("2000")],
  2: [toNano("250"), toNano("250")],
  3: [toNano("0.5"), toNano("0.5")],
};
const TIER_SELL_FLOORS: Record<number, readonly number[]> = {
  0: [3000, 9000, 15000],
  1: [10000, 25000, 50000],
  2: [60000, 180000, 420000],
  3: [30, 90, 150],
};
const REWARD_SCALE = 1_000_000_000_000_000_000_000_000n;
const TON_API_ENDPOINT = "https://testnet.tonapi.io/v2/blockchain/accounts";
const CHART_HISTORY_LIMIT = 500;

type PoolState = {
  phase: number;
  tier: number;
  window: number;
  tonReserve: bigint;
  tokenReserve: bigint;
  unpairedTokens: bigint;
  rewardPot: bigint;
  allocatedRewards: bigint;
  launchTime: number;
  holdAccumSec: number;
  lastAboveAt: number;
  buySeq: number;
  closedAfterBuySeq: number;
  graduationFeePaid: bigint;
  lockedTon: bigint;
  graduationTokenDeposit: bigint;
  tonDepositSent: boolean;
  tokenDepositSent: boolean;
  escrowBurnSent: boolean;
  lpLocked: boolean;
  minterGraduated: boolean;
  factoryAddress: Address;
  minterAddress: Address;
  escrowAddress: Address;
  lockerAddress: Address;
  treasuryAddress: Address;
};

type WalletState = {
  address: Address;
  balance: bigint;
  loyaltyBalance: bigint;
  pendingRewards: bigint;
  claimableRewards: bigint;
  graduated: boolean;
  operationPending: boolean;
};

type FactoryState = {
  adminAddress: Address;
  treasuryAddress: Address;
  dedustFactoryAddress: Address;
  dedustNativeVaultAddress: Address;
  paused: boolean;
  launchCount: bigint;
  testProfileEnabled: boolean;
};

type LaunchAddresses = {
  poolAddress: Address;
  minterAddress: Address;
  escrowAddress: Address;
  lockerAddress: Address;
};

type LaunchedToken = {
  nonce: bigint;
  poolAddress: Address;
  minterAddress: Address;
  name: string;
  symbol: string;
};

type ActiveLaunch = LaunchAddresses & {
  state: PoolState;
  marketCap: bigint;
};

type CreatedLaunch = LaunchAddresses & {
  factoryAddress: Address;
  active: boolean;
};

type ChartPoint = {
  timestamp: number;
  marketCap: bigint;
};

const phases = ["Locked", "Open", "Closed", "Graduating", "Graduated"];

type TonApiMethodResult = {
  success: boolean;
  exit_code: number;
  stack: { type: string; num?: string; cell?: string }[];
};

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null;
}

function chartHistoryKey(address: Address): string {
  return `rugdex:chart:${address.toRawString()}`;
}

function loadChartHistory(address: Address): ChartPoint[] {
  try {
    const raw = window.localStorage.getItem(chartHistoryKey(address));
    if (raw === null) return [];
    const parsed: unknown = JSON.parse(raw);
    if (!Array.isArray(parsed)) throw new Error("Cached chart data is not an array.");
    return parsed.map((item): ChartPoint => {
      if (
        !isRecord(item) ||
        typeof item.timestamp !== "number" ||
        !Number.isSafeInteger(item.timestamp) ||
        typeof item.marketCap !== "string" ||
        !/^\d+$/.test(item.marketCap)
      ) {
        throw new Error("Cached chart data contains an invalid sample.");
      }
      return { timestamp: item.timestamp, marketCap: BigInt(item.marketCap) };
    }).slice(-CHART_HISTORY_LIMIT);
  } catch (cause) {
    console.warn("Could not load saved chart samples.", cause);
    return [];
  }
}

function saveChartHistory(address: Address, points: ChartPoint[]): void {
  try {
    window.localStorage.setItem(
      chartHistoryKey(address),
      JSON.stringify(points.map(({ timestamp, marketCap }) => ({
        timestamp,
        marketCap: marketCap.toString(),
      }))),
    );
  } catch (cause) {
    console.warn("Could not save chart samples.", cause);
  }
}

function isTonApiMethodResult(value: unknown): value is TonApiMethodResult {
  if (!isRecord(value)) return false;
  const result = value;
  return (
    typeof result.success === "boolean" &&
    typeof result.exit_code === "number" &&
    Array.isArray(result.stack) &&
    result.stack.every(
      (item) =>
        isRecord(item) &&
        typeof item.type === "string" &&
          (item.num === undefined || typeof item.num === "string") &&
          (item.cell === undefined || typeof item.cell === "string"),
    )
  );
}

function parseTonApiInteger(value: string): bigint {
  if (/^-0x[0-9a-f]+$/i.test(value)) {
    return -BigInt(value.slice(1));
  }
  return BigInt(value);
}

let tonApiRequestQueue: Promise<void> = Promise.resolve();
let lastTonApiRequestAt = 0;

function enqueueTonApiRequest<T>(request: () => Promise<T>): Promise<T> {
  const result = tonApiRequestQueue.then(async () => {
    const waitMs = Math.max(0, 500 - (Date.now() - lastTonApiRequestAt));
    if (waitMs > 0) {
      await new Promise<void>((resolve) => window.setTimeout(resolve, waitMs));
    }
    lastTonApiRequestAt = Date.now();
    return request();
  });
  tonApiRequestQueue = result.then(() => undefined, () => undefined);
  return result;
}

async function runGetMethod(
  account: Address,
  method: string,
  args: string[] = [],
): Promise<(bigint | Cell | null)[]> {
  const query = new URLSearchParams();
  args.forEach((arg) => query.append("args", arg));
  const queryString = args.length > 0 ? `?${query.toString()}` : "";
  const url = `${TON_API_ENDPOINT}/${account.toString()}/methods/${encodeURIComponent(method)}${queryString}`;
  let response: Response;
  for (let attempt = 0; ; attempt += 1) {
    response = await enqueueTonApiRequest(() => fetch(url));
    if (response.status !== 429 || attempt >= 4) break;

    const retryAfter = response.headers.get("Retry-After");
    const retryAfterSeconds = retryAfter === null ? Number.NaN : Number(retryAfter);
    const retryAfterDate = retryAfter === null ? Number.NaN : Date.parse(retryAfter);
    const delay = Number.isFinite(retryAfterSeconds)
      ? Math.max(0, retryAfterSeconds * 1000)
      : Number.isFinite(retryAfterDate)
        ? Math.max(0, retryAfterDate - Date.now())
        : Math.min(30_000, 1000 * 2 ** attempt) + Math.random() * 250;
    await new Promise<void>((resolve) => window.setTimeout(resolve, delay));
  }
  if (!response.ok) {
    const message =
      response.status === 429
        ? "TON testnet RPC is still busy after automatic retries. Try again shortly."
        : `TON testnet RPC request failed (${response.status}).`;
    throw new Error(message);
  }
  const result: unknown = await response.json();
  if (!isTonApiMethodResult(result)) {
    throw new Error("TON testnet RPC returned an invalid contract response.");
  }
  if (!result.success) {
    throw new Error(`Contract read failed with exit code ${result.exit_code}.`);
  }
  return result.stack.map((item) => {
    if (item.type === "null") {
      return null;
    }
    if (item.type === "num" && typeof item.num === "string") {
      return parseTonApiInteger(item.num);
    }
    if (item.type === "cell" && typeof item.cell === "string") {
      return Cell.fromBoc(Buffer.from(item.cell, "hex"))[0];
    }
    throw new Error("Contract returned an unsupported stack value.");
  });
}

function stackNumber(values: (bigint | Cell | null)[], index: number): bigint {
  const value = values[index];
  if (typeof value !== "bigint") {
    throw new Error("Contract returned an unexpected value.");
  }
  return value;
}

function stackAddress(values: (bigint | Cell | null)[], index: number): Address {
  const value = values[index];
  if (!(value instanceof Cell)) {
    throw new Error("Contract returned an unexpected address.");
  }
  return value.beginParse().loadAddress();
}

function stackBoolean(values: (bigint | Cell | null)[], index: number): boolean {
  return stackNumber(values, index) !== 0n;
}

async function readFactoryState(address: Address): Promise<FactoryState> {
  const [factory, testProfile] = await Promise.all([
    runGetMethod(address, "get_factory_state"),
    runGetMethod(address, "get_test_profile_enabled"),
  ]);
  if (factory.length < 6 || testProfile.length < 1) {
    throw new Error("Factory returned incomplete state.");
  }
  return {
    adminAddress: stackAddress(factory, 0),
    treasuryAddress: stackAddress(factory, 1),
    dedustFactoryAddress: stackAddress(factory, 2),
    dedustNativeVaultAddress: stackAddress(factory, 3),
    paused: stackBoolean(factory, 4),
    launchCount: stackNumber(factory, 5),
    testProfileEnabled: stackBoolean(testProfile, 0),
  };
}

async function readTokenDisplayMetadata(
  minterAddress: Address,
  nonce: bigint,
): Promise<{ name: string; symbol: string }> {
  const fallback = { name: `Launch #${nonce + 1n}`, symbol: "" };
  try {
    const jettonData = await runGetMethod(minterAddress, "get_jetton_data");
    const content = jettonData[3];
    if (!(content instanceof Cell)) return fallback;
    const slice = content.beginParse();
    if (Number(slice.loadUint(8)) !== 1) return fallback;
    const uri = slice.loadStringTail().trim();
    if (!uri || new URL(uri).protocol !== "https:") return fallback;
    const response = await fetch(uri);
    if (!response.ok) return fallback;
    const metadata: unknown = await response.json();
    if (typeof metadata !== "object" || metadata === null) return fallback;
    const values = metadata as Record<string, unknown>;
    return {
      name: typeof values.name === "string" && values.name.trim()
        ? values.name.trim()
        : fallback.name,
      symbol: typeof values.symbol === "string" ? values.symbol.trim() : "",
    };
  } catch {
    return fallback;
  }
}

async function readLaunchAddresses(
  factoryAddress: Address,
  nonce: bigint,
  metadata: Cell,
): Promise<LaunchAddresses> {
  const result = await runGetMethod(factoryAddress, "get_launch_addresses", [
    nonce.toString(),
    metadata.toBoc().toString("base64"),
  ]);
  if (result.length < 4) {
    throw new Error("Factory returned incomplete launch addresses.");
  }
  return {
    poolAddress: stackAddress(result, 0),
    minterAddress: stackAddress(result, 1),
    escrowAddress: stackAddress(result, 2),
    lockerAddress: stackAddress(result, 3),
  };
}

async function readLaunchedTokens(factoryAddress: Address): Promise<LaunchedToken[]> {
  const factory = await readFactoryState(factoryAddress);
  if (factory.launchCount > BigInt(Number.MAX_SAFE_INTEGER)) {
    throw new Error("Factory launch count is too large to list safely.");
  }

  const emptyMetadata = beginCell().endCell();
  const tokens: LaunchedToken[] = [];
  const launchCount = Number(factory.launchCount);
  for (let start = 0; start < launchCount; start += 4) {
    const batch = await Promise.all(
      Array.from(
        { length: Math.min(4, launchCount - start) },
        async (_, offset): Promise<LaunchedToken> => {
          const nonce = BigInt(start + offset);
          const { poolAddress } = await readLaunchAddresses(
            factoryAddress,
            nonce,
            emptyMetadata,
          );
          const addresses = await runGetMethod(poolAddress, "get_pool_addresses");
          if (addresses.length < 2) {
            throw new Error(`Launch ${nonce + 1n} returned incomplete pool addresses.`);
          }
          const deployedFactory = stackAddress(addresses, 0);
          if (!deployedFactory.equals(factoryAddress)) {
            throw new Error(`Launch ${nonce + 1n} does not belong to this factory.`);
          }
          const minterAddress = stackAddress(addresses, 1);
          const metadata = await readTokenDisplayMetadata(minterAddress, nonce);
          return {
            nonce,
            poolAddress,
            minterAddress,
            ...metadata,
          };
        },
      ),
    );
    tokens.push(...batch);
  }
  return tokens;
}

async function findActiveLaunch(
  factoryAddress: Address,
  firstNonce: bigint,
  latestNonce: bigint,
  tier: number,
  metadata: Cell,
  firstAddresses: LaunchAddresses,
): Promise<ActiveLaunch> {
  let lastError = "No deployed launch matched the submitted profile.";
  const searchEnd = latestNonce < firstNonce + 5n ? latestNonce : firstNonce + 5n;
  for (let nonce = firstNonce; nonce < searchEnd; nonce += 1n) {
    let addresses: LaunchAddresses;
    try {
      addresses = nonce === firstNonce
        ? firstAddresses
        : await readLaunchAddresses(factoryAddress, nonce, metadata);
    } catch (cause) {
      lastError = cause instanceof Error ? cause.message : "Could not derive launch addresses.";
      continue;
    }

    try {
      const current = await readPoolState(addresses.poolAddress, addresses.minterAddress);
      if (
        current.state.factoryAddress.equals(factoryAddress) &&
        current.state.minterAddress.equals(addresses.minterAddress) &&
        current.state.tier === tier
      ) {
        return { ...addresses, state: current.state, marketCap: current.marketCap };
      }
      lastError = "A deployed pool did not match the selected factory and profile.";
    } catch (cause) {
      lastError = cause instanceof Error ? cause.message : "The new pool is not visible yet.";
    }
  }
  throw new Error(lastError);
}

function formatTon(amount: bigint): string {
  return Number(fromNano(amount)).toLocaleString(undefined, {
    maximumFractionDigits: 4,
  });
}

function formatTonValue(amount: number): string {
  return amount.toLocaleString(undefined, { maximumFractionDigits: 4 });
}

function formatUsdtFromTon(amount: bigint, tonUsdPrice: number | null): string {
  if (tonUsdPrice === null) return "USDT unavailable";
  const usd = Number(fromNano(amount)) * tonUsdPrice;
  return `$${usd.toLocaleString(undefined, {
    maximumFractionDigits: usd < 1000 ? 2 : 0,
  })}`;
}

function parseTonInput(value: string): bigint | null {
  if (!/^(?:\d+|\d*\.\d+)$/.test(value)) return null;
  try {
    return toNano(value);
  } catch {
    return null;
  }
}

function parseTokenInput(value: string): bigint | null {
  return parseTonInput(value);
}

function formatTokens(amount: bigint): string {
  return Number(fromNano(amount)).toLocaleString(undefined, {
    maximumFractionDigits: 2,
  });
}

function shortenedAddress(address: string): string {
  return `${address.slice(0, 8)}...${address.slice(-6)}`;
}

function graduationThreshold(tier: number): bigint {
  return GRADUATION_THRESHOLDS[tier] ?? GRADUATION_THRESHOLDS[3];
}

async function readPoolState(
  poolAddress: Address,
  minterAddress: Address,
): Promise<{
  state: PoolState;
  marketCap: bigint;
}> {
  const [stateResult, marketCapResult, gate, grad, addresses, minterGraduated] = await Promise.all([
    runGetMethod(poolAddress, "get_pool_state"),
    runGetMethod(poolAddress, "get_spot_market_cap"),
    runGetMethod(poolAddress, "get_gate_state"),
    runGetMethod(poolAddress, "get_graduation_state"),
    runGetMethod(poolAddress, "get_pool_addresses"),
    runGetMethod(minterAddress, "is_graduated"),
  ]);
  if (
    stateResult.length < 9 ||
    marketCapResult.length < 1 ||
    gate.length < 6 ||
    grad.length < 8 ||
    addresses.length < 5 ||
    minterGraduated.length < 1
  ) {
    throw new Error("The pool returned incomplete state.");
  }
  const state: PoolState = {
    phase: Number(stackNumber(stateResult, 0)),
    tier: Number(stackNumber(stateResult, 1)),
    window: Number(stackNumber(stateResult, 2)),
    tonReserve: stackNumber(stateResult, 3),
    tokenReserve: stackNumber(stateResult, 4),
    unpairedTokens: stackNumber(stateResult, 5),
    rewardPot: stackNumber(stateResult, 6),
    allocatedRewards: stackNumber(stateResult, 7),
    launchTime: Number(stackNumber(stateResult, 8)),
    holdAccumSec: Number(stackNumber(gate, 2)),
    lastAboveAt: Number(stackNumber(gate, 3)),
    buySeq: Number(stackNumber(gate, 4)),
    closedAfterBuySeq: Number(stackNumber(gate, 5)),
    graduationFeePaid: stackNumber(grad, 1),
    lockedTon: stackNumber(grad, 2),
    graduationTokenDeposit: stackNumber(grad, 3),
    tonDepositSent: stackBoolean(grad, 4),
    tokenDepositSent: stackBoolean(grad, 5),
    escrowBurnSent: stackBoolean(grad, 6),
    lpLocked: stackBoolean(grad, 7),
    minterGraduated: stackBoolean(minterGraduated, 0),
    factoryAddress: stackAddress(addresses, 0),
    minterAddress: stackAddress(addresses, 1),
    escrowAddress: stackAddress(addresses, 2),
    lockerAddress: stackAddress(addresses, 3),
    treasuryAddress: stackAddress(addresses, 4),
  };

  return { state, marketCap: stackNumber(marketCapResult, 0) };
}

async function readBuyQuote(poolAddress: Address, amount: bigint): Promise<bigint> {
  const result = await runGetMethod(poolAddress, "get_quote_buy", [
    amount.toString(),
  ]);
  if (result.length < 1) {
    throw new Error("The pool returned an empty buy quote.");
  }
  return stackNumber(result, 0);
}

async function readSellQuote(poolAddress: Address, amount: bigint): Promise<{
  tonOut: bigint;
  forfeited: bigint;
  breach: boolean;
}> {
  const result = await runGetMethod(poolAddress, "get_quote_sell", [
    amount.toString(),
  ]);
  if (result.length < 3) {
    throw new Error("The pool returned an incomplete sell quote.");
  }
  return {
    tonOut: stackNumber(result, 0),
    forfeited: stackNumber(result, 1),
    breach: stackBoolean(result, 2),
  };
}

async function readWalletState(
  owner: Address,
  poolAddress: Address,
  minterAddress: Address,
): Promise<WalletState> {
  const walletAddressResult = await runGetMethod(
    minterAddress,
    "get_wallet_address",
    [owner.toRawString()],
  );
  if (walletAddressResult.length < 1) {
    throw new Error("The token contract returned no wallet address.");
  }
  const address = stackAddress(walletAddressResult, 0);
  const [walletData, loyalty, globals, pool] = await Promise.all([
    runGetMethod(address, "get_wallet_data"),
    runGetMethod(address, "get_loyalty_data"),
    runGetMethod(poolAddress, "get_loyalty_globals"),
    runGetMethod(poolAddress, "get_pool_state"),
  ]);
  if (walletData.length < 1 || loyalty.length < 7 || globals.length < 5 || pool.length < 8) {
    throw new Error("The token wallet returned incomplete state.");
  }
  const holderBalance = stackNumber(loyalty, 0);
  const accA1 = stackNumber(globals, 2);
  const accA2 = stackNumber(globals, 3);
  const debtA1 = stackNumber(loyalty, 2);
  const debtA2 = stackNumber(loyalty, 3);
  const deltaA1 = accA1 >= debtA1 ? accA1 - debtA1 : 0n;
  const deltaA2 = accA2 >= debtA2 ? accA2 - debtA2 : 0n;
  const term1 = holderBalance * deltaA1;
  const term2 = stackNumber(loyalty, 1) * deltaA2;
  const earned = accA2 === 0n
    ? term1 / REWARD_SCALE
    : term1 > term2
      ? (term1 - term2) / REWARD_SCALE
      : 0n;
  const claimable = stackNumber(loyalty, 4) + earned;
  return {
    address,
    balance: stackNumber(walletData, 0),
    loyaltyBalance: holderBalance,
    pendingRewards: stackNumber(loyalty, 4),
    claimableRewards: claimable < stackNumber(pool, 7) ? claimable : stackNumber(pool, 7),
    graduated: stackBoolean(loyalty, 5),
    operationPending: stackBoolean(loyalty, 6),
  };
}

function App() {
  const wallet = useTonWallet();
  const [tonConnectUI] = useTonConnectUI();
  const [activePoolAddress, setActivePoolAddress] = useState(POOL_ADDRESS);
  const [activeMinterAddress, setActiveMinterAddress] = useState(MINTER_ADDRESS);
  const [launchedTokens, setLaunchedTokens] = useState<LaunchedToken[]>([]);
  const [loadingTokens, setLoadingTokens] = useState(true);
  const [tokenListError, setTokenListError] = useState("");
  const tokenListInitialized = useRef(false);
  const [poolAddressInput, setPoolAddressInput] = useState(POOL_ADDRESS.toString());
  const [minterAddressInput, setMinterAddressInput] = useState(MINTER_ADDRESS.toString());
  const [addressError, setAddressError] = useState("");
  const [pool, setPool] = useState<PoolState | null>(null);
  const [marketCap, setMarketCap] = useState<bigint>(0n);
  const [chartHistory, setChartHistory] = useState<ChartPoint[]>(() =>
    loadChartHistory(POOL_ADDRESS),
  );
  const [buyAmount, setBuyAmount] = useState("0.1");
  const [quote, setQuote] = useState<bigint | null>(null);
  const [tradeMode, setTradeMode] = useState<"buy" | "sell">("buy");
  const [sellAmount, setSellAmount] = useState("1");
  const [sellQuote, setSellQuote] = useState<{
    tonOut: bigint;
    forfeited: bigint;
    breach: boolean;
  } | null>(null);
  const [sellQuoteError, setSellQuoteError] = useState("");
  const [transferDestination, setTransferDestination] = useState("");
  const [transferAmount, setTransferAmount] = useState("1");
  const [burnAmount, setBurnAmount] = useState("1");
  const [factoryAddressInput, setFactoryAddressInput] = useState(() => {
    const savedAddress = window.localStorage.getItem("rugdex.factoryAddress");
    try {
      const parsed = savedAddress ? Address.parse(savedAddress) : null;
      if (
        parsed &&
        [PREVIOUS_FACTORY_ADDRESS, LEGACY_FACTORY_ADDRESS, OLDER_FACTORY_ADDRESS]
          .some((legacy) => legacy.equals(parsed))
      ) {
        return FACTORY_ADDRESS.toString();
      }
      return parsed?.toString() ?? FACTORY_ADDRESS.toString();
    } catch {
      return FACTORY_ADDRESS.toString();
    }
  });
  const [factoryInfo, setFactoryInfo] = useState<FactoryState | null>(null);
  const [factoryError, setFactoryError] = useState("");
  const [factoryMessage, setFactoryMessage] = useState("");
  const [factoryBusy, setFactoryBusy] = useState(false);
  const [deployFactoryBusy, setDeployFactoryBusy] = useState(false);
  const [withdrawBusy, setWithdrawBusy] = useState(false);
  const [withdrawMessage, setWithdrawMessage] = useState("");
  const [withdrawError, setWithdrawError] = useState("");
  const [factoryTreasury, setFactoryTreasury] = useState("");
  const [factoryDedust, setFactoryDedust] = useState("");
  const [factoryNativeVault, setFactoryNativeVault] = useState("");
  const [launchTier, setLaunchTier] = useState("3");
  const [launchSeed, setLaunchSeed] = useState("0.5");
  const [metadataUri, setMetadataUri] = useState("");
  const [createdLaunch, setCreatedLaunch] = useState<CreatedLaunch | null>(null);
  const [launchSubmitted, setLaunchSubmitted] = useState(false);
  const [walletState, setWalletState] = useState<WalletState | null>(null);
  const [walletReadError, setWalletReadError] = useState("");
  const [loading, setLoading] = useState(false);
  const [walletBusy, setWalletBusy] = useState(false);
  const [confirmGraduation, setConfirmGraduation] = useState(false);
  const [refreshing, setRefreshing] = useState(false);
  const [tonUsdPrice, setTonUsdPrice] = useState<number | null>(null);
  const [message, setMessage] = useState("");
  const [error, setError] = useState("");

  useEffect(() => {
    let cancelled = false;
    const refreshPrice = async () => {
      try {
        const response = await fetch(
          "https://api.coingecko.com/api/v3/simple/price?ids=the-open-network&vs_currencies=usd",
        );
        if (!response.ok) return;
        const data: unknown = await response.json();
        if (
          typeof data === "object" &&
          data !== null &&
          "the-open-network" in data &&
          typeof (data as Record<string, unknown>)["the-open-network"] === "object"
        ) {
          const ton = (data as Record<string, { usd?: unknown }>)["the-open-network"];
          if (typeof ton.usd === "number" && ton.usd > 0) {
            if (!cancelled) setTonUsdPrice(ton.usd);
          }
        }
      } catch {
        // Market-cap calculations remain TON-native when the display feed is unavailable.
      }
    };
    void refreshPrice();
    const timer = window.setInterval(() => void refreshPrice(), 60_000);
    return () => {
      cancelled = true;
      window.clearInterval(timer);
    };
  }, []);

  const onTestnet = wallet?.account.chain === TESTNET_CHAIN;
  const walletAddress = useMemo(
    () => wallet?.account.address ? Address.parse(wallet.account.address) : null,
    [wallet?.account.address],
  );
  const tonViewerUrl = useMemo(
    () => `https://testnet.tonviewer.com/${activePoolAddress.toString()}`,
    [activePoolAddress],
  );
  const minterUrl = useMemo(
    () => `https://testnet.tonviewer.com/${activeMinterAddress.toString()}`,
    [activeMinterAddress],
  );

  const refresh = useCallback(async () => {
    setRefreshing(true);
    setError("");
    try {
      const current = await readPoolState(activePoolAddress, activeMinterAddress);
      if (!current.state.minterAddress.equals(activeMinterAddress)) {
        throw new Error("The selected jetton master does not match this pool.");
      }
      setPool(current.state);
      if (current.marketCap > 0n) {
        setMarketCap(current.marketCap);
        setChartHistory((points) => {
          if (points.at(-1)?.marketCap === current.marketCap) return points;
          const next = [
            ...points,
            {
              timestamp: Math.max(Date.now(), (points.at(-1)?.timestamp ?? 0) + 1),
              marketCap: current.marketCap,
            },
          ].slice(-CHART_HISTORY_LIMIT);
          saveChartHistory(activePoolAddress, next);
          return next;
        });
      }
    } catch (cause) {
      setError(
        cause instanceof Error
          ? cause.message
          : "Could not read the testnet pool. Try refreshing in a moment.",
      );
    } finally {
      setRefreshing(false);
    }
  }, [activeMinterAddress, activePoolAddress]);

  const refreshWallet = useCallback(async () => {
    if (!walletAddress || !onTestnet) {
      setWalletState(null);
      setWalletReadError("");
      return;
    }
    try {
      setWalletState(
        await readWalletState(walletAddress, activePoolAddress, activeMinterAddress),
      );
      setWalletReadError("");
    } catch (cause) {
      setWalletState(null);
      setWalletReadError(
        cause instanceof Error ? cause.message : "Could not read your token wallet.",
      );
    }
  }, [activeMinterAddress, activePoolAddress, onTestnet, walletAddress]);

  const applyPoolAddresses = () => {
    setAddressError("");
    try {
      const poolAddress = Address.parse(poolAddressInput.trim());
      const minterAddress = Address.parse(minterAddressInput.trim());
      setActivePoolAddress(poolAddress);
      setActiveMinterAddress(minterAddress);
      setPool(null);
      setMarketCap(0n);
      setChartHistory(loadChartHistory(poolAddress));
      setWalletState(null);
      setSellAmount("1");
      setQuote(null);
      setConfirmGraduation(false);
      setError("");
      setMessage("");
    } catch (cause) {
      setAddressError(cause instanceof Error ? cause.message : "Enter valid TON addresses.");
    }
  };

  useEffect(() => {
    void refresh();
    const timer = window.setInterval(() => void refresh(), 60_000);
    return () => window.clearInterval(timer);
  }, [refresh]);

  useEffect(() => {
    void refreshWallet();
    const timer = window.setInterval(() => void refreshWallet(), 60_000);
    return () => window.clearInterval(timer);
  }, [refreshWallet]);

  useEffect(() => {
    let cancelled = false;
    const refreshLaunchedTokens = async () => {
      try {
        const tokenLists = await Promise.all(
          [...new Map([
            ...TOKEN_FACTORY_ADDRESSES.map((factoryAddress) => [factoryAddress.toRawString(), factoryAddress] as const),
            ...(factoryInfo
              ? [[Address.parse(factoryAddressInput.trim()).toRawString(), Address.parse(factoryAddressInput.trim())] as const]
              : []),
          ]).values()].map((factoryAddress) =>
            readLaunchedTokens(factoryAddress),
          ),
        );
        const tokens = [...new Map(
          tokenLists.flat().map((token) => [token.poolAddress.toRawString(), token]),
        ).values()];
        if (cancelled) return;
        setLaunchedTokens(tokens);
        setTokenListError("");
        if (!tokenListInitialized.current) {
          tokenListInitialized.current = true;
          if (tokens.length > 0 && !tokens.some((token) => token.poolAddress.equals(activePoolAddress))) {
            setActivePoolAddress(tokens[0].poolAddress);
            setActiveMinterAddress(tokens[0].minterAddress);
            setPoolAddressInput(tokens[0].poolAddress.toString());
            setMinterAddressInput(tokens[0].minterAddress.toString());
          }
        }
      } catch (cause) {
        if (!cancelled) {
          setTokenListError(
            cause instanceof Error ? cause.message : "Could not load Rugdex launches.",
          );
        }
      } finally {
        if (!cancelled) setLoadingTokens(false);
      }
    };
    void refreshLaunchedTokens();
    const timer = window.setInterval(() => void refreshLaunchedTokens(), 300_000);
    return () => {
      cancelled = true;
      window.clearInterval(timer);
    };
  }, [createdLaunch?.active, factoryInfo, factoryAddressInput]);

  const buy = async () => {
    if (!wallet || !onTestnet || !isTradable || !pool) return;
    setLoading(true);
    setError("");
    setMessage("");
    try {
      const amount = toNano(buyAmount);
      if (amount < toNano("0.1") || amount > toNano(String(MAX_BUY))) {
        throw new Error("Buy amount must be between 0.1 and 1 TON.");
      }
      const currentQuote = await readBuyQuote(activePoolAddress, amount);
      if (currentQuote === 0n) {
        throw new Error("This pool cannot fill the requested buy. Refresh pool state and try again.");
      }
      setQuote(currentQuote);
      const projected = currentQuote < pool.tokenReserve
        ? ((pool.tonReserve + amount) * TOTAL_SUPPLY) / (pool.tokenReserve - currentQuote)
        : null;
      const buyWillGraduate =
        projected !== null && projected >= graduationThreshold(pool.tier);
      if (buyWillGraduate && !confirmGraduation) {
        setConfirmGraduation(true);
        setMessage("This buy is estimated to graduate the pool. Review the warning, then confirm.");
        return;
      }
      const minTokensOut = (currentQuote * 9_900n) / 10_000n;
      const deadline = Math.floor(Date.now() / 1000) + 600;
      const body = beginCell()
        .storeUint(0x52470102, 32)
        .storeUint(BigInt(Date.now()), 64)
        .storeCoins(amount)
        .storeCoins(minTokensOut)
        .storeUint(deadline, 64)
        .endCell();

      await tonConnectUI.sendTransaction({
        validUntil: deadline,
        network: TESTNET_CHAIN,
        messages: [
          {
            address: activePoolAddress.toString(),
            amount: (amount + BUY_GAS).toString(),
            payload: body.toBoc().toString("base64"),
          },
        ],
      });
      setQuote(null);
      setConfirmGraduation(false);
      setMessage("Buy submitted. Pool balances will refresh after confirmation.");
      window.setTimeout(() => void refresh(), 5_000);
    } catch (cause) {
      setError(
        cause instanceof Error ? cause.message : "The wallet transaction failed.",
      );
    } finally {
      setLoading(false);
    }
  };

  const sell = async () => {
    if (!walletAddress || !walletState || !onTestnet || !isTradable || !pool) return;
    setLoading(true);
    setError("");
    setMessage("");
    try {
      const amount = parseTokenInput(sellAmount);
      if (amount === null || amount < toNano("1") || amount > walletState.balance) {
        throw new Error("Enter a sell amount between 1 token and your wallet balance.");
      }
      if (amount > TOTAL_SUPPLY - pool.tokenReserve) {
        throw new Error("The pool cannot receive that many tokens back.");
      }
      const currentQuote = await readSellQuote(activePoolAddress, amount);
      if (currentQuote.tonOut === 0n) {
        throw new Error("This sell would return no TON; increase the sell amount.");
      }
      const minTonOut = (currentQuote.tonOut * 9_900n) / 10_000n;
      const deadline = Math.floor(Date.now() / 1000) + 600;
      const forwardPayload = beginCell()
        .storeCoins(minTonOut)
        .storeUint(deadline, 64)
        .endCell();
      const body = beginCell()
        .storeUint(0x0f8a7ea5, 32)
        .storeUint(BigInt(Date.now()), 64)
        .storeCoins(amount)
        .storeAddress(activePoolAddress)
        .storeAddress(walletAddress)
        .storeBit(0)
        .storeCoins(toNano("0.15"))
        .storeBit(1)
        .storeRef(forwardPayload)
        .endCell();
      await tonConnectUI.sendTransaction({
        validUntil: deadline,
        network: TESTNET_CHAIN,
        messages: [{
          address: walletState.address.toString(),
          amount: SELL_GAS.toString(),
          payload: body.toBoc().toString("base64"),
        }],
      });
      setMessage("Sell submitted. The wallet syncs with the pool after confirmation.");
      window.setTimeout(() => {
        void refresh();
        void refreshWallet();
      }, 5_000);
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : "The sell transaction failed.");
    } finally {
      setLoading(false);
    }
  };

  const submitWalletAction = async (
    body: Cell,
    destination: Address,
    action: string,
    value: bigint,
  ) => {
    if (!walletAddress || !onTestnet) return;
    setWalletBusy(true);
    setError("");
    setMessage("");
    try {
      const deadline = Math.floor(Date.now() / 1000) + 600;
      await tonConnectUI.sendTransaction({
        validUntil: deadline,
        network: TESTNET_CHAIN,
        messages: [{
          address: destination.toString(),
          amount: value.toString(),
          payload: body.toBoc().toString("base64"),
        }],
      });
      setMessage(`${action} submitted. Contract state will refresh after confirmation.`);
      window.setTimeout(() => {
        void refresh();
        void refreshWallet();
      }, 5_000);
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : `The ${action} transaction failed.`);
    } finally {
      setWalletBusy(false);
    }
  };

  const claimRewards = async () => {
    if (!walletState) return;
    await submitWalletAction(
      beginCell()
        .storeUint(0x52470305, 32)
        .storeUint(BigInt(Date.now()), 64)
        .endCell(),
      walletState.address,
      "claim",
      CLAIM_GAS,
    );
  };

  const claimRefund = async () => {
    await submitWalletAction(
      beginCell()
        .storeUint(0x52470105, 32)
        .storeUint(BigInt(Date.now()), 64)
        .endCell(),
      activePoolAddress,
      "refund claim",
      toNano("0.1"),
    );
  };

  const runPoolAction = async (operation: "graduate" | "retry graduation") => {
    const opcode = operation === "graduate" ? 0x52470106 : 0x52470107;
    await submitWalletAction(
      beginCell().storeUint(opcode, 32).storeUint(BigInt(Date.now()), 64).endCell(),
      activePoolAddress,
      operation,
      POOL_ACTION_GAS,
    );
  };

  const transferTokens = async () => {
    if (!walletAddress || !walletState) return;
    setError("");
    try {
      const amount = parseTokenInput(transferAmount);
      if (amount === null || amount <= 0n || amount > walletState.balance) {
        throw new Error("Enter a valid amount within your token-wallet balance.");
      }
      const destination = Address.parse(transferDestination);
      const body = beginCell()
        .storeUint(0x0f8a7ea5, 32)
        .storeUint(BigInt(Date.now()), 64)
        .storeCoins(amount)
        .storeAddress(destination)
        .storeAddress(walletAddress)
        .storeBit(0)
        .storeCoins(0)
        .storeBit(0)
        .endCell();
      await submitWalletAction(body, walletState.address, "transfer", WALLET_TRANSFER_GAS);
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : "Could not prepare the transfer.");
    }
  };

  const burnTokens = async () => {
    if (!walletAddress || !walletState) return;
    setError("");
    try {
      const amount = parseTokenInput(burnAmount);
      if (amount === null || amount <= 0n || amount > walletState.balance) {
        throw new Error("Enter a valid amount within your token-wallet balance.");
      }
      const body = beginCell()
        .storeUint(0x595f07bc, 32)
        .storeUint(BigInt(Date.now()), 64)
        .storeCoins(amount)
        .storeAddress(walletAddress)
        .storeBit(0)
        .endCell();
      await submitWalletAction(body, walletState.address, "burn", WALLET_TRANSFER_GAS);
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : "Could not prepare the burn.");
    }
  };

  const inspectFactory = async (): Promise<{
    address: Address;
    state: FactoryState;
  }> => {
    const address = Address.parse(factoryAddressInput.trim());
    const state = await readFactoryState(address);
    window.localStorage.setItem("rugdex.factoryAddress", address.toString());
    setFactoryInfo(state);
    setFactoryTreasury(state.treasuryAddress.toString());
    setFactoryDedust(state.dedustFactoryAddress.toString());
    setFactoryNativeVault(state.dedustNativeVaultAddress.toString());
    setFactoryError("");
    return { address, state };
  };

  const checkFactory = async () => {
    setFactoryError("");
    setFactoryInfo(null);
    try {
      await inspectFactory();
    } catch (cause) {
      setFactoryError(cause instanceof Error ? cause.message : "Could not read factory state.");
    }
  };

  const deployUpdatedFactory = async () => {
    if (!walletAddress || !onTestnet || deployFactoryBusy) return;
    setDeployFactoryBusy(true);
    setFactoryError("");
    setFactoryMessage("");
    try {
      const existingFactory = await readFactoryState(FACTORY_ADDRESS);
      const response = await fetch(
        `${import.meta.env.BASE_URL}deploy/testnet-contract-code.json`,
      );
      if (!response.ok) throw new Error("Could not load the updated contract code.");
      const artifacts = (await response.json()) as Record<string, unknown>;
      const readCode = (key: string): Cell => {
        const encoded = artifacts[key];
        if (typeof encoded !== "string") {
          throw new Error(`Deployment artifact ${key} is missing.`);
        }
        const cells = Cell.fromBoc(Buffer.from(encoded, "base64"));
        if (cells.length !== 1) throw new Error(`Deployment artifact ${key} is invalid.`);
        return cells[0];
      };

      const config = beginCell()
        .storeAddress(walletAddress)
        .storeAddress(existingFactory.dedustFactoryAddress)
        .storeAddress(existingFactory.dedustNativeVaultAddress)
        .endCell();
      const dedustCodes = beginCell()
        .storeRef(readCode("dedustJettonVault"))
        .storeRef(readCode("dedustPool"))
        .storeRef(readCode("dedustLpWallet"))
        .endCell();
      const data = beginCell()
        .storeAddress(walletAddress)
        .storeBit(false)
        .storeUint(0, 64)
        .storeRef(config)
        .storeRef(dedustCodes)
        .storeBit(true)
        .endCell();
      const stateInit = { code: readCode("launchpadFactory"), data };
      const factoryAddress = contractAddress(0, stateInit);
      const stateInitBoc = beginCell()
        .store(storeStateInit(stateInit))
        .endCell()
        .toBoc()
        .toString("base64");

      await tonConnectUI.sendTransaction({
        validUntil: Math.floor(Date.now() / 1000) + 600,
        network: TESTNET_CHAIN,
        messages: [{
          address: factoryAddress.toString(),
          amount: toNano("0.3").toString(),
          stateInit: stateInitBoc,
          payload: beginCell().storeUint(0xd372158c, 32).endCell().toBoc().toString("base64"),
        }],
      });

      setFactoryAddressInput(factoryAddress.toString());
      window.localStorage.setItem("rugdex.factoryAddress", factoryAddress.toString());
      setFactoryMessage(
        `Deployment submitted. Checking new factory ${factoryAddress.toString()}…`,
      );
      for (let attempt = 0; attempt < 15; attempt += 1) {
        await new Promise<void>((resolve) => window.setTimeout(resolve, 2_000));
        try {
          const state = await readFactoryState(factoryAddress);
          setFactoryInfo(state);
          setFactoryTreasury(state.treasuryAddress.toString());
          setFactoryDedust(state.dedustFactoryAddress.toString());
          setFactoryNativeVault(state.dedustNativeVaultAddress.toString());
          setFactoryMessage("Updated factory deployed. This wallet is its admin and treasury.");
          return;
        } catch {
          // Wait for testnet confirmation before offering the new factory for launches.
        }
      }
      setFactoryInfo(null);
      setFactoryMessage(
        `Transaction submitted. If TonConnect approved it, read factory again at ${factoryAddress.toString()}.`,
      );
    } catch (cause) {
      setFactoryError(
        cause instanceof Error ? cause.message : "Could not deploy the updated factory.",
      );
    } finally {
      setDeployFactoryBusy(false);
    }
  };

  useEffect(() => {
    void checkFactory();
  }, []);

  const activateCreatedLaunch = (
    launch: CreatedLaunch,
    poolState: PoolState,
    launchMarketCap: bigint,
  ) => {
    setActivePoolAddress(launch.poolAddress);
    setActiveMinterAddress(launch.minterAddress);
    setPoolAddressInput(launch.poolAddress.toString());
    setMinterAddressInput(launch.minterAddress.toString());
    setPool(poolState);
    setMarketCap(launchMarketCap);
    setChartHistory(loadChartHistory(launch.poolAddress));
    setWalletState(null);
    setError("");
    setMessage("");
    setCreatedLaunch({ ...launch, active: true });
  };

  const loadCreatedLaunch = async () => {
    if (!createdLaunch) return;
    setFactoryBusy(true);
    setFactoryError("");
    try {
      const current = await readPoolState(
        createdLaunch.poolAddress,
        createdLaunch.minterAddress,
      );
      if (
        !current.state.factoryAddress.equals(createdLaunch.factoryAddress) ||
        !current.state.minterAddress.equals(createdLaunch.minterAddress)
      ) {
        throw new Error("The generated addresses do not match an active launch.");
      }
      activateCreatedLaunch(createdLaunch, current.state, current.marketCap);
      setFactoryMessage("Launch verified and loaded in the trading view.");
    } catch (cause) {
      setFactoryError(
        cause instanceof Error
          ? cause.message
          : "The launch contracts are not available yet. Try again shortly.",
      );
    } finally {
      setFactoryBusy(false);
    }
  };

  const createLaunch = async () => {
    if (!walletAddress || !onTestnet) return;
    setFactoryBusy(true);
    setFactoryError("");
    setFactoryMessage("");
    setCreatedLaunch(null);
    setLaunchSubmitted(false);
    try {
      const { address: factory, state } = await inspectFactory();
      if (state.paused) throw new Error("This factory is paused.");
      const tier = Number(launchTier);
      if (tier === 3 && !state.testProfileEnabled) {
        throw new Error("This factory does not have the test profile enabled.");
      }
      const seedTon = parseTonInput(launchSeed);
      const range = LAUNCH_SEED_RANGES[tier];
      if (!range || seedTon === null || seedTon < range[0] || seedTon > range[1]) {
        throw new Error("Seed amount is outside the selected profile's permitted range.");
      }
      const metadataUrl = metadataUri.trim();
      let metadataProtocol: string;
      try {
        metadataProtocol = new URL(metadataUrl).protocol;
      } catch {
        throw new Error("Enter a valid HTTPS metadata JSON URL.");
      }
      if (metadataProtocol !== "https:" || new TextEncoder().encode(metadataUrl).length > 120) {
        throw new Error("Enter an HTTPS metadata JSON URL no longer than 120 bytes.");
      }
      const metadata = beginCell().storeUint(1, 8).storeStringTail(metadataUrl).endCell();
      const addresses = await readLaunchAddresses(factory, state.launchCount, metadata);
      const body = beginCell()
        .storeUint(0x52470001, 32)
        .storeUint(BigInt(Date.now()), 64)
        .storeUint(tier, 8)
        .storeCoins(seedTon)
        .storeRef(metadata)
        .endCell();
      const deadline = Math.floor(Date.now() / 1000) + 600;
      await tonConnectUI.sendTransaction({
        validUntil: deadline,
        network: TESTNET_CHAIN,
        messages: [{
          address: factory.toString(),
          amount: (seedTon + toNano("3.5")).toString(),
          payload: body.toBoc().toString("base64"),
        }],
      });
      const launch: CreatedLaunch = {
        factoryAddress: factory,
        ...addresses,
        active: false,
      };
      setCreatedLaunch(launch);
      setLaunchSubmitted(true);
      setFactoryMessage("Wallet approved. Waiting for the launch contracts to appear on testnet.");

      let lastError = "The factory has not processed this launch yet.";
      for (let attempt = 0; attempt < 12; attempt += 1) {
        if (attempt > 0) {
          await new Promise<void>((resolve) => window.setTimeout(resolve, 2_500));
        }
        try {
          const currentFactory = await readFactoryState(factory);
          setFactoryInfo(currentFactory);
          if (currentFactory.launchCount <= state.launchCount) continue;

          const currentPool = await findActiveLaunch(
            factory,
            state.launchCount,
            currentFactory.launchCount,
            tier,
            metadata,
            addresses,
          );
          const activeLaunch: CreatedLaunch = {
            factoryAddress: factory,
            poolAddress: currentPool.poolAddress,
            minterAddress: currentPool.minterAddress,
            escrowAddress: currentPool.escrowAddress,
            lockerAddress: currentPool.lockerAddress,
            active: false,
          };
          activateCreatedLaunch(activeLaunch, currentPool.state, currentPool.marketCap);
          setFactoryMessage("Launch created and loaded in the trading view.");
          return;
        } catch (cause) {
          lastError = cause instanceof Error
            ? cause.message
            : "The testnet RPC has not confirmed the launch.";
        }
      }
      throw new Error(
        `The wallet approved the launch, but its pool is not confirmed yet. The predicted addresses are shown below; retry loading in a few seconds. ${lastError}`,
      );
    } catch (cause) {
      setFactoryError(cause instanceof Error ? cause.message : "Could not create the launch.");
    } finally {
      setFactoryBusy(false);
      setLaunchSubmitted(false);
    }
  };

  const updateFactoryAdmin = async (operation: "pause" | "config") => {
    if (!walletAddress || !onTestnet || !factoryInfo) return;
    setFactoryBusy(true);
    setFactoryError("");
    setFactoryMessage("");
    try {
      if (!walletAddress.equals(factoryInfo.adminAddress)) {
        throw new Error("Connect the factory administrator wallet to use admin controls.");
      }
      const factoryAddress = Address.parse(factoryAddressInput.trim());
      const queryId = BigInt(Date.now());
      let body: Cell;
      if (operation === "pause") {
        body = beginCell()
          .storeUint(0x52470002, 32)
          .storeUint(queryId, 64)
          .storeBit(!factoryInfo.paused)
          .endCell();
      } else {
        body = beginCell()
          .storeUint(0x52470003, 32)
          .storeUint(queryId, 64)
          .storeAddress(Address.parse(factoryTreasury.trim()))
          .storeAddress(Address.parse(factoryDedust.trim()))
          .storeAddress(Address.parse(factoryNativeVault.trim()))
          .endCell();
      }
      const deadline = Math.floor(Date.now() / 1000) + 600;
      await tonConnectUI.sendTransaction({
        validUntil: deadline,
        network: TESTNET_CHAIN,
        messages: [{
          address: factoryAddress.toString(),
          amount: toNano("0.1").toString(),
          payload: body.toBoc().toString("base64"),
        }],
      });
      setFactoryMessage(operation === "pause" ? "Factory pause update submitted." : "Factory configuration update submitted.");
      window.setTimeout(() => void checkFactory(), 8_000);
    } catch (cause) {
      setFactoryError(cause instanceof Error ? cause.message : "Could not update factory settings.");
    } finally {
      setFactoryBusy(false);
    }
  };

  const withdrawAllTestTon = async () => {
    if (!walletAddress || !onTestnet || !pool) return;
    if (!window.confirm(
      `Withdraw the entire TON balance from this test pool to ${TEST_TON_WITHDRAWAL_ADDRESS}? This can interrupt trading, refunds, and rewards.`,
    )) return;

    setWithdrawBusy(true);
    setWithdrawMessage("");
    setWithdrawError("");
    try {
      if (!walletAddress.equals(TEST_TON_WITHDRAWAL_WALLET)) {
        throw new Error("Connect the designated withdrawal wallet to withdraw test TON.");
      }
      if (pool.tier !== 3) {
        throw new Error("Withdrawals are only enabled for test-tier pools.");
      }

      const body = beginCell()
        .storeUint(0x5247010a, 32)
        .storeUint(BigInt(Date.now()), 64)
        .endCell();
      await tonConnectUI.sendTransaction({
        validUntil: Math.floor(Date.now() / 1000) + 600,
        network: TESTNET_CHAIN,
        messages: [{
          address: activePoolAddress.toString(),
          amount: toNano("0.2").toString(),
          payload: body.toBoc().toString("base64"),
        }],
      });
      setWithdrawMessage(`Withdrawal submitted to ${TEST_TON_WITHDRAWAL_ADDRESS}.`);
    } catch (cause) {
      setWithdrawError(cause instanceof Error ? cause.message : "Could not withdraw test TON.");
    } finally {
      setWithdrawBusy(false);
    }
  };

  const isFactoryAdmin =
    !!walletAddress && !!factoryInfo && walletAddress.equals(factoryInfo.adminAddress);
  const isTestWithdrawalWallet =
    !!walletAddress && walletAddress.equals(TEST_TON_WITHDRAWAL_WALLET);
  const selectedSeedRange = LAUNCH_SEED_RANGES[Number(launchTier)];
  const launchSeedCoins = parseTonInput(launchSeed);
  const launchFundingRequired =
    launchSeedCoins === null ? null : launchSeedCoins + toNano("3.5");
  const launchSeedValid =
    selectedSeedRange !== undefined &&
    launchSeedCoins !== null &&
    launchSeedCoins >= selectedSeedRange[0] &&
    launchSeedCoins <= selectedSeedRange[1];

  const isTradable = pool !== null && pool.phase < 3;
  const selectedToken = launchedTokens.find((token) =>
    token.poolAddress.equals(activePoolAddress),
  ) ?? null;
  const selectedTokenLabel = selectedToken
    ? `${selectedToken.name}${selectedToken.symbol && selectedToken.symbol !== selectedToken.name ? ` · ${selectedToken.symbol}` : ""}`
    : `Pool ${shortenedAddress(activePoolAddress.toString())}`;
  const buyAmountCoins = parseTonInput(buyAmount);
  const sellAmountCoins = parseTokenInput(sellAmount);
  const grossSellTokensAfterFee =
    sellAmountCoins === null ? null : (sellAmountCoins * 9_900n) / 10_000n;
  const grossSellTonOut =
    pool !== null &&
    isTradable &&
    sellAmountCoins !== null &&
    sellAmountCoins >= toNano("1") &&
    sellAmountCoins <= TOTAL_SUPPLY - pool.tokenReserve &&
    grossSellTokensAfterFee !== null
      ? (pool.tonReserve * grossSellTokensAfterFee) /
        (pool.tokenReserve + grossSellTokensAfterFee)
      : null;
  const forfeitedTonValue =
    pool !== null && sellQuote !== null && pool.tokenReserve > 0n
      ? (pool.tonReserve * sellQuote.forfeited) / pool.tokenReserve
      : null;

  useEffect(() => {
    let cancelled = false;
    setSellQuote(null);
    setSellQuoteError("");
    if (
      tradeMode !== "sell" ||
      !isTradable ||
      sellAmountCoins === null ||
      sellAmountCoins < toNano("1")
    ) {
      return () => {
        cancelled = true;
      };
    }

    const timer = window.setTimeout(() => {
      void readSellQuote(activePoolAddress, sellAmountCoins).then(
        (result) => {
          if (!cancelled) setSellQuote(result);
        },
        (cause: unknown) => {
          if (!cancelled) {
            setSellQuoteError(
              cause instanceof Error ? cause.message : "Could not estimate this sell.",
            );
          }
        },
      );
    }, 500);

    return () => {
      cancelled = true;
      window.clearTimeout(timer);
    };
  }, [activePoolAddress, isTradable, pool, sellAmountCoins, tradeMode]);

  const projectedMarketCap =
    pool !== null &&
    quote !== null &&
    buyAmountCoins !== null &&
    quote < pool.tokenReserve
      ? ((pool.tonReserve + buyAmountCoins) * TOTAL_SUPPLY) /
        (pool.tokenReserve - quote)
      : null;
  const willGraduate =
    projectedMarketCap !== null &&
    pool !== null &&
    projectedMarketCap >= graduationThreshold(pool.tier);
  const graduationProgress =
    pool !== null && pool.phase >= 3
      ? 100
      : marketCap > 0n
    ? Math.min(
        Number((marketCap * 10_000n) / graduationThreshold(pool?.tier ?? 3)) / 100,
        100,
      )
      : 0;
  const chartValues = chartHistory.map(({ marketCap: value }) =>
    Number(fromNano(value)),
  );
  const chartTierFloors = pool ? TIER_SELL_FLOORS[pool.tier] ?? [] : [];
  const chartScaleValues = [...chartValues, ...chartTierFloors];
  const chartMin = chartScaleValues.length ? Math.min(...chartScaleValues) : 0;
  const chartMax = chartScaleValues.length ? Math.max(...chartScaleValues) : 1;
  const chartPadding = Math.max((chartMax - chartMin) * 0.08, chartMax * 0.04, 0.1);
  const chartFloor = Math.max(0, chartMin - chartPadding);
  const chartCeiling = chartMax + chartPadding;
  const firstChartTimestamp = chartHistory[0]?.timestamp ?? 0;
  const lastChartTimestamp = chartHistory.at(-1)?.timestamp ?? firstChartTimestamp;
  const chartTimeSpan = lastChartTimestamp - firstChartTimestamp;
  const chartCoordinates = chartValues.map((value, index) => {
    const timestamp = chartHistory[index].timestamp;
    const x = chartTimeSpan > 0
      ? ((timestamp - firstChartTimestamp) / chartTimeSpan) * 720
      : chartValues.length === 1
        ? 720
        : (index / (chartValues.length - 1)) * 720;
    const y = 206 - ((value - chartFloor) / (chartCeiling - chartFloor)) * 166;
    return { x, y };
  });
  const chartFloorLines = chartTierFloors.map((value, index) => ({
    value,
    y: 206 - ((value - chartFloor) / (chartCeiling - chartFloor)) * 166,
    active: pool?.phase !== undefined && pool.phase < 3 && pool.window === index,
    label: `W${index + 1} floor ${formatTonValue(value)} TON`,
  }));
  const chartLine = chartCoordinates.length > 1
    ? chartCoordinates
        .map(({ x, y }, index) => `${index === 0 ? "M" : "L"} ${x} ${y}`)
        .join(" ")
    : "";
  const chartArea = chartCoordinates.length > 1
    ? `${chartLine} L 720 220 L 0 220 Z`
    : "";
  const chartStartTime = chartHistory[0]?.timestamp
    ? new Date(chartHistory[0].timestamp).toLocaleTimeString([], {
        hour: "2-digit",
        minute: "2-digit",
      })
    : "Waiting for data";

  return (
    <div className="site-shell">
      <header className="site-header">
        <a className="brand" href="#top" aria-label="Rugdex home">
          <span className="brand-mark">R</span>
          <span className="brand-copy">
            <strong>RUGDEX</strong>
            <small>ON TON</small>
          </span>
        </a>
        <nav className="main-nav" aria-label="Main navigation">
          <a href="#chart">Explore</a>
          <a href="#trade">Trade</a>
          <a href="#launch">Launch</a>
          <a href="#about">About</a>
        </nav>
        <div className="header-actions">
          <span className="network-chip"><i /> TON TESTNET</span>
          <div className="connect-control"><TonConnectButton /></div>
        </div>
      </header>

      <main id="top">
        <section className="hero">
          <div className="hero-copy">
            <div className="eyebrow"><span className="eyebrow-line" /> A NEW WAY TO LAUNCH ON TON</div>
            <h1>Find your next<br /><em>on-chain</em> move.</h1>
            <p className="hero-description">
              Explore and trade Rugdex token launches powered by transparent,
              on-chain liquidity curves.
            </p>
            <div className="hero-actions">
              <a className="button-primary" href="#trade">
                Buy test tokens <span aria-hidden="true">↘</span>
              </a>
              <a className="text-link" href="#chart">
                View live chart <span aria-hidden="true">↓</span>
              </a>
            </div>
            <div className="hero-assurance">
              <span className="assurance-icon">!</span>
              Testnet only. Tokens have no real-world value.
            </div>
          </div>

          <article className="trade-card hero-trade-card" id="trade">
            <div className="trade-heading">
              <div>
                <span className="mini-label">
                  {tradeMode === "sell" ? `${selectedTokenLabel} → TON` : `${selectedTokenLabel} · TESTNET`}
                </span>
                <h2>{tradeMode === "buy" ? "Buy tokens" : "Sell tokens"}</h2>
              </div>
              <div className="trade-token-mark">T</div>
            </div>
            <div className="trade-mode-tabs" role="tablist" aria-label="Trade direction">
              <button
                role="tab"
                aria-selected={tradeMode === "buy"}
                className={tradeMode === "buy" ? "selected" : ""}
                onClick={() => {
                  setTradeMode("buy");
                  setQuote(null);
                  setError("");
                }}
              >
                Buy
              </button>
              <button
                role="tab"
                aria-selected={tradeMode === "sell"}
                className={tradeMode === "sell" ? "selected" : ""}
                onClick={() => {
                  setTradeMode("sell");
                  setQuote(null);
                  setError("");
                }}
              >
                Sell
              </button>
            </div>
            <label className="mini-label amount-label" htmlFor="launched-token">TOKEN</label>
            <select
              className="text-input token-select"
              id="launched-token"
              value={activePoolAddress.toString()}
              disabled={loadingTokens || launchedTokens.length === 0}
              onChange={(event) => {
                const token = launchedTokens.find(
                  (item) => item.poolAddress.toString() === event.target.value,
                );
                if (!token) return;
                setActivePoolAddress(token.poolAddress);
                setActiveMinterAddress(token.minterAddress);
                setPoolAddressInput(token.poolAddress.toString());
                setMinterAddressInput(token.minterAddress.toString());
                setPool(null);
                setMarketCap(0n);
                setChartHistory(loadChartHistory(token.poolAddress));
                setWalletState(null);
                setSellAmount("1");
                setQuote(null);
                setConfirmGraduation(false);
                setError("");
                setMessage("");
              }}
            >
              {loadingTokens && <option value={activePoolAddress.toString()}>Loading Rugdex launches…</option>}
              {!loadingTokens && launchedTokens.length === 0 && (
                <option value={activePoolAddress.toString()}>No deployed launches found</option>
              )}
              {launchedTokens.length > 0 &&
                !selectedToken &&
                <option value={activePoolAddress.toString()}>
                  Current pool · {shortenedAddress(activePoolAddress.toString())}
                </option>}
              {launchedTokens.map((token) => (
                <option key={token.poolAddress.toRawString()} value={token.poolAddress.toString()}>
                  {token.name}{token.symbol && token.symbol !== token.name ? ` · ${token.symbol}` : ""} · CA {shortenedAddress(token.minterAddress.toString())}
                </option>
              ))}
            </select>
            {tokenListError && <p className="inline-alert" role="alert">{tokenListError}</p>}
            {tradeMode === "buy" ? (
              <>
            <label className="mini-label amount-label" htmlFor="buy-amount">YOU PAY</label>
            <div className="amount-box">
              <input
                id="buy-amount"
                type="number"
                min="0.1"
                max={MAX_BUY}
                step="0.1"
                inputMode="decimal"
                value={buyAmount}
                disabled={!isTradable}
                onChange={(event) => {
                  setBuyAmount(event.target.value);
                  setQuote(null);
                  setConfirmGraduation(false);
                  setError("");
                }}
                aria-label="TON amount to buy with"
              />
              <span className="amount-currency"><b className="ton-symbol">T</b> TON</span>
            </div>
            {buyAmountCoins !== null && (
              <p className="trade-note">
                TON value: {formatUsdtFromTon(buyAmountCoins, tonUsdPrice)}
              </p>
            )}
            <div className="quick-amounts" aria-label="Quick buy amounts">
              {["0.1", "0.25", "0.5", "1"].map((amount) => (
                <button
                  key={amount}
                  className={buyAmount === amount ? "selected" : ""}
                  disabled={!isTradable}
                  onClick={() => {
                    setBuyAmount(amount);
                    setQuote(null);
                    setConfirmGraduation(false);
                    setError("");
                  }}
                >
                  {amount}
                </button>
              ))}
            </div>
            <div className="receive-row">
              <span className="mini-label">YOU RECEIVE</span>
              <span>
                {quote !== null
                  ? `≥ ${formatTokens((quote * 9_900n) / 10_000n)}`
                  : "Calculated at submission"}
              </span>
            </div>
            {projectedMarketCap !== null && (
              <div className={`quote-impact ${willGraduate ? "is-warning" : ""}`}>
                <span>Estimated post-buy market cap</span>
                <strong>{formatTon(projectedMarketCap)} TON · {formatUsdtFromTon(projectedMarketCap, tonUsdPrice)}</strong>
              </div>
            )}
            {willGraduate && (
              <p className="inline-alert" role="alert">
                This buy is estimated to cross the {pool ? formatTon(graduationThreshold(pool.tier)) : "tier"} TON graduation threshold. The curve will stop accepting buys afterward.
              </p>
            )}
            <p className="trade-note">{pool ? `${formatTon(graduationThreshold(pool.tier))} TON · ${formatUsdtFromTon(graduationThreshold(pool.tier), tonUsdPrice)}` : "Tier-based"} graduation threshold · 1% slippage protection · 0.25 TON gas included</p>
            {!isTradable && pool && (
              <p className="inline-alert" role="status">
                {pool.phase >= 4
                  ? "This pool has graduated; the contract blocks further buys."
                  : "This pool is graduating; the contract has stopped buys."}
              </p>
            )}
            {isTradable && !wallet && (
              <p className="wallet-hint">Connect a testnet wallet to submit a buy.</p>
            )}
            {wallet && !onTestnet && (
              <p className="inline-alert">Switch your wallet network to TON testnet before trading.</p>
            )}
            <div className="trade-actions single">
              <button
                className="button-primary buy-button"
                onClick={() => void buy()}
                disabled={!wallet || !onTestnet || !isTradable || loading}
              >
                {loading
                  ? "Check your wallet…"
                  : willGraduate
                    ? confirmGraduation
                      ? "Confirm & graduate"
                      : "Review graduation"
                    : "Buy test tokens"}
                {!loading && <span aria-hidden="true">↗</span>}
              </button>
            </div>
              </>
            ) : (
              <>
                <label className="mini-label amount-label" htmlFor="sell-amount">YOU SELL</label>
                <div className="amount-box">
                  <input
                    id="sell-amount"
                    type="number"
                    min="1"
                    step="1"
                    inputMode="decimal"
                    value={sellAmount}
                    disabled={!isTradable}
                    onChange={(event) => {
                      setSellAmount(event.target.value);
                      setError("");
                    }}
                    aria-label="Token amount to sell"
                  />
                  <span className="amount-currency">{selectedTokenLabel}</span>
                </div>
                <div className="quick-amounts" aria-label="Quick sell amounts">
                  {["25", "50", "75", "100"].map((percent) => (
                    <button
                      key={percent}
                      disabled={!walletState || walletState.balance === 0n || !isTradable}
                      onClick={() => {
                        if (!walletState) return;
                        const nextAmount = (walletState.balance * BigInt(percent)) / 100n;
                        setSellAmount(fromNano(nextAmount));
                        setError("");
                      }}
                    >
                      {percent}%
                    </button>
                  ))}
                </div>
                <label className="mini-label amount-label" htmlFor="sell-estimate">GROSS TON OUT · BEFORE FORFEIT</label>
                <div className="amount-box output-amount">
                  <output id="sell-estimate" aria-live="polite">
                    {grossSellTonOut !== null
                      ? `~ ${formatTon(grossSellTonOut)}`
                      : sellQuoteError
                        ? "Unavailable"
                        : sellAmountCoins !== null && sellAmountCoins >= toNano("1")
                          ? "Updating…"
                          : "—"}
                  </output>
                  <span className="amount-currency"><b className="ton-symbol">T</b> TON</span>
                </div>
                <div className={`quote-impact${sellQuote && sellQuote.forfeited > 0n ? " is-warning" : ""}`}>
                  <span>
                    {sellQuote && sellQuote.forfeited > 0n
                      ? `Token forfeiture · ${sellQuote.breach ? "floor breach" : "pool not open"} (30%)`
                      : "Estimated tokens forfeited"}
                  </span>
                  <strong>
                    {sellQuote
                      ? `${formatTokens(sellQuote.forfeited)} tokens · ~${forfeitedTonValue === null ? "—" : formatTon(forfeitedTonValue)} TON`
                      : sellQuoteError
                        ? "Unavailable"
                        : sellAmountCoins !== null && sellAmountCoins >= toNano("1")
                          ? "Calculating…"
                          : "—"}
                  </strong>
                </div>
                {sellQuoteError && <p className="inline-alert" role="status">{sellQuoteError}</p>}
                <p className="trade-note">
                  Forfeit row shows token amount and approximate TON spot value. Gross estimate includes all entered tokens; actual TON is lower when forfeiture applies. · 1% slippage · 0.4 TON gas
                </p>
                {!wallet && <p className="wallet-hint">Connect a TON testnet wallet to sell.</p>}
                {wallet && onTestnet && walletReadError && (
                  <p className="inline-alert" role="alert">{walletReadError}</p>
                )}
                <div className="trade-actions single">
                  <button
                    className="button-primary buy-button"
                    onClick={() => void sell()}
                    disabled={!wallet || !onTestnet || !isTradable || loading || !walletState || walletState.operationPending}
                  >
                    {loading ? "Check your wallet…" : "Sell tokens"}
                    {!loading && <span aria-hidden="true">↗</span>}
                  </button>
                </div>
              </>
            )}
            {error && <p className="inline-alert" role="alert">{error}</p>}
            {message && <p className="inline-success" role="status">{message}</p>}
          </article>
        </section>

        <section className="metrics-strip" aria-label="Live pool metrics">
          <div className="metric">
            <span className="mini-label">POOL STATUS</span>
            <strong>{pool ? phases[pool.phase] ?? "Unknown" : "Connecting…"}</strong>
          </div>
          <div className="metric">
            <span className="mini-label">TON RESERVE</span>
            <strong>{pool ? `${formatTon(pool.tonReserve)} TON · ${formatUsdtFromTon(pool.tonReserve, tonUsdPrice)}` : "—"}</strong>
          </div>
          <div className="metric">
            <span className="mini-label">TOKEN RESERVE</span>
            <strong>{pool ? formatTokens(pool.tokenReserve) : "—"}</strong>
          </div>
          <div className="metric">
            <span className="mini-label">LAUNCH PROFILE</span>
            <strong>
              {pool
                ? pool.tier === 0
                  ? "Standard"
                  : pool.tier === 1
                    ? "Max"
                    : pool.tier === 2
                      ? "Pro"
                      : "Test · Small seed"
                : "—"}
            </strong>
          </div>
          <div className="metrics-source">
            <span className="source-pulse" />
            Live contract data
            <span>·</span>
            TON testnet
          </div>
        </section>

        <section id="launch" className="account-section launch-section" aria-label="Create a token launch">
          <div className="section-heading">
            <div>
              <span className="eyebrow">RUGDEX LAUNCHPAD</span>
              <h2>Start a token launch.</h2>
            </div>
            <p>Choose a launch profile, provide a hosted TEP-64 metadata JSON URL, and approve the testnet transaction. Pool and token addresses appear here once they are live.</p>
          </div>
          <article className="details-card launch-card">
            <div className="details-heading">
              <div>
                <span className="mini-label">FACTORY CONFIGURATION</span>
                <h3>{factoryInfo ? factoryInfo.paused ? "Factory paused" : "Factory ready" : "Connect a launch factory"}</h3>
              </div>
              <span className="chain-mark">CREATE</span>
            </div>
            <label className="mini-label amount-label" htmlFor="factory-address">FACTORY ADDRESS</label>
            <div className="launch-factory-row">
              <input
                className="text-input"
                id="factory-address"
                value={factoryAddressInput}
                onChange={(event) => {
                  setFactoryAddressInput(event.target.value);
                  setFactoryInfo(null);
                  setFactoryError("");
                }}
                placeholder="TON testnet LaunchpadFactory address"
                autoComplete="off"
              />
              <button className="button-secondary" onClick={() => void checkFactory()} disabled={!factoryAddressInput.trim() || factoryBusy}>Read factory</button>
            </div>
            {factoryInfo && (
              <p className="trade-note">
                Launch count: {factoryInfo.launchCount.toString()} · Test profile: {factoryInfo.testProfileEnabled ? "enabled" : "disabled"}
              </p>
            )}
            <div className="factory-deploy-action">
              <button
                className="button-secondary"
                onClick={() => void deployUpdatedFactory()}
                disabled={!wallet || !onTestnet || deployFactoryBusy || factoryBusy}
              >
                {deployFactoryBusy ? "Deploying updated factory…" : "Deploy updated testnet factory"}
              </button>
              <p className="trade-note">
                TonConnect will ask this testnet wallet to deploy the updated contract with 0.3 TON. The connected wallet becomes the new factory admin and treasury.
              </p>
            </div>
            <div className="launch-fields">
              <div>
                <label className="mini-label" htmlFor="launch-tier">PROFILE</label>
                <select
                  className="text-input"
                  id="launch-tier"
                  value={launchTier}
                  onChange={(event) => {
                    setLaunchTier(event.target.value);
                    setLaunchSeed(event.target.value === "3" ? "0.5" : event.target.value === "0" ? "50" : event.target.value === "1" ? "500" : "250");
                  }}
                >
                  <option value="0">Standard — 50 TON seed</option>
                  <option value="1">Max — 500–2,000 TON seed</option>
                  <option value="2">Pro — 250 TON seed</option>
                  <option value="3" disabled={!factoryInfo?.testProfileEnabled}>Test — 0.5 TON seed</option>
                </select>
              </div>
              <div>
                <label className="mini-label" htmlFor="launch-seed">SEED AMOUNT (TON)</label>
                <input
                  className="text-input"
                  id="launch-seed"
                  type="number"
                  min={selectedSeedRange ? formatTon(selectedSeedRange[0]) : undefined}
                  max={selectedSeedRange ? formatTon(selectedSeedRange[1]) : undefined}
                  step="any"
                  inputMode="decimal"
                  value={launchSeed}
                  onChange={(event) => setLaunchSeed(event.target.value)}
                />
              </div>
            </div>
            <label className="mini-label amount-label" htmlFor="metadata-uri">TEP-64 METADATA JSON URL</label>
            <input
              className="text-input"
              id="metadata-uri"
              type="url"
              value={metadataUri}
              onChange={(event) => setMetadataUri(event.target.value)}
              placeholder="https://example.com/token-metadata.json"
            />
            <p className="trade-note">
              The HTTPS URL is stored as standard off-chain Jetton metadata. Its JSON should include <code>name</code>, <code>symbol</code>, and <code>image</code>. Seed range: {selectedSeedRange ? `${formatTon(selectedSeedRange[0])}–${formatTon(selectedSeedRange[1])} TON` : "unavailable"}.
              {launchFundingRequired !== null && ` Wallet send: ${formatTon(launchFundingRequired)} TON (seed plus deployment/reserve budget), excluding wallet fees.`}
            </p>
            {wallet && !onTestnet && <p className="inline-alert">Switch the connected wallet to TON testnet.</p>}
            {!wallet && <p className="wallet-hint">Connect a testnet wallet to create launches.</p>}
            {factoryError && <p className="inline-alert" role="alert">{factoryError}</p>}
            {factoryMessage && <p className="inline-success" role="status">{factoryMessage}</p>}
            {createdLaunch && (
              <div className="launch-result" role="status">
                <div className="launch-result-heading">
                  <span className="mini-label">CREATED LAUNCH</span>
                  <strong>{createdLaunch.active ? "Verified and loaded" : "Waiting for testnet confirmation"}</strong>
                </div>
                <dl>
                  {([
                    ["Pool", createdLaunch.poolAddress],
                    ["Jetton master", createdLaunch.minterAddress],
                    ["Escrow", createdLaunch.escrowAddress],
                    ["LP locker", createdLaunch.lockerAddress],
                  ] as const).map(([label, address]) => (
                    <div key={label}>
                      <dt>{label}</dt>
                      <dd>
                        <a
                          href={`https://testnet.tonviewer.com/${address.toString()}`}
                          target="_blank"
                          rel="noreferrer"
                        >
                          {address.toString()}
                        </a>
                      </dd>
                    </div>
                  ))}
                </dl>
                {createdLaunch.active ? (
                  <a className="button-secondary" href="#trade">Trade this launch</a>
                ) : (
                  <button
                    className="button-secondary"
                    onClick={() => void loadCreatedLaunch()}
                    disabled={factoryBusy}
                  >
                    {factoryBusy ? "Checking testnet…" : "Check and load launch"}
                  </button>
                )}
              </div>
            )}
            <div className="account-actions">
              <button
                className="button-primary"
                onClick={() => void createLaunch()}
                disabled={!wallet || !onTestnet || !factoryAddressInput.trim() || !factoryInfo || factoryInfo.paused || !launchSeedValid || (launchTier === "3" && !factoryInfo.testProfileEnabled) || factoryBusy}
              >
                {factoryBusy ? launchSubmitted ? "Waiting for launch…" : "Check your wallet…" : "Create launch"}
              </button>
              {factoryInfo?.paused && <span className="trade-note">The factory is currently paused.</span>}
            </div>
            {isFactoryAdmin && (
              <div className="factory-admin">
                <span className="mini-label">FACTORY ADMIN</span>
                <div className="account-actions">
                  <button className="button-secondary" onClick={() => void updateFactoryAdmin("pause")} disabled={factoryBusy}>
                    {factoryInfo.paused ? "Unpause factory" : "Pause factory"}
                  </button>
                </div>
                <div className="launch-fields">
                  <div>
                    <label className="mini-label" htmlFor="factory-treasury">TREASURY ADDRESS</label>
                    <input className="text-input" id="factory-treasury" value={factoryTreasury} onChange={(event) => setFactoryTreasury(event.target.value)} />
                  </div>
                  <div>
                    <label className="mini-label" htmlFor="factory-dedust">DEDUST FACTORY ADDRESS</label>
                    <input className="text-input" id="factory-dedust" value={factoryDedust} onChange={(event) => setFactoryDedust(event.target.value)} />
                  </div>
                  <div>
                    <label className="mini-label" htmlFor="factory-native-vault">DEDUST NATIVE VAULT</label>
                    <input className="text-input" id="factory-native-vault" value={factoryNativeVault} onChange={(event) => setFactoryNativeVault(event.target.value)} />
                  </div>
                </div>
                <div className="account-actions">
                  <button className="button-secondary" onClick={() => void updateFactoryAdmin("config")} disabled={factoryBusy}>Update factory config</button>
                </div>
              </div>
            )}
            {wallet && factoryInfo && !isFactoryAdmin && (
              <p className="trade-note">Admin controls are restricted by the factory contract to {shortenedAddress(factoryInfo.adminAddress.toString())}.</p>
            )}
          </article>
          <article className="details-card launch-card attach-card">
            <div className="details-heading">
              <div>
                <span className="mini-label">USE ANOTHER DEPLOYED LAUNCH</span>
                <h3>Connect its pool and token addresses.</h3>
              </div>
              <span className="chain-mark">LOAD</span>
            </div>
            <div className="launch-fields">
              <div>
                <label className="mini-label" htmlFor="active-pool">LAUNCH POOL ADDRESS</label>
                <input className="text-input" id="active-pool" value={poolAddressInput} onChange={(event) => setPoolAddressInput(event.target.value)} />
              </div>
              <div>
                <label className="mini-label" htmlFor="active-minter">JETTON MASTER ADDRESS</label>
                <input className="text-input" id="active-minter" value={minterAddressInput} onChange={(event) => setMinterAddressInput(event.target.value)} />
              </div>
            </div>
            {addressError && <p className="inline-alert" role="alert">{addressError}</p>}
            <p className="trade-note">After launch creation, use the factory transaction trace to find the pool and minter addresses. The UI verifies the minter against the pool contract before switching.</p>
            <div className="account-actions">
              <button className="button-secondary" onClick={applyPoolAddresses}>Load launch</button>
              <span className="trade-note">{pool ? `Current pool: ${shortenedAddress(activePoolAddress.toString())}` : "Pool not loaded"}</span>
            </div>
          </article>
        </section>

        <section className="account-section" aria-label="Pool and token-wallet actions">
          <div className="section-heading">
            <div>
              <span className="eyebrow">CONTRACT CONTROLS</span>
              <h2>Manage your position.</h2>
            </div>
            <p>Claims and pool actions are sent directly to the live testnet contracts. Check gas and network before confirming.</p>
          </div>
          <div className="account-grid">
            <article className="details-card account-card">
              <div className="details-heading">
                <div>
                  <span className="mini-label">CONNECTED WALLET</span>
                  <h3>{walletAddress ? shortenedAddress(walletAddress.toString()) : "Connect to continue"}</h3>
                </div>
                <span className="chain-mark">TESTNET</span>
              </div>
              {wallet && !onTestnet && (
                <p className="inline-alert">Switch the connected wallet to TON testnet.</p>
              )}
              {wallet && onTestnet && walletReadError && (
                <p className="inline-alert" role="alert">{walletReadError}</p>
              )}
              <div className="account-stats">
                <div><span className="mini-label">TOKEN BALANCE</span><strong>{walletState ? formatTokens(walletState.balance) : "—"}</strong></div>
                <div><span className="mini-label">CLAIMABLE REWARDS</span><strong>{walletState ? formatTokens(walletState.claimableRewards) : "—"}</strong></div>
                <div><span className="mini-label">UNDISTRIBUTED REWARDS</span><strong>{pool ? `${formatTokens(pool.rewardPot)} tokens` : "—"}</strong></div>
                <div><span className="mini-label">ACTIVE WINDOW</span><strong>{pool ? `${pool.window} · ${pool.holdAccumSec}s hold` : "—"}</strong></div>
              </div>
              <div className="account-actions">
                <button
                  className="button-primary"
                  onClick={() => void claimRewards()}
                  disabled={!wallet || !onTestnet || !walletState || walletState.claimableRewards === 0n || walletState.operationPending || walletBusy}
                >
                  {walletBusy ? "Check your wallet…" : "Claim holder rewards"}
                </button>
                <button
                  className="button-secondary"
                  onClick={() => void claimRefund()}
                  disabled={!wallet || !onTestnet || walletBusy}
                >
                  Claim TON refund
                </button>
              </div>
              <p className="trade-note">The token reward pot is undistributed until eligible holders receive rewards under the selected pool’s rules. Claimable rewards are this wallet’s accrued amount, capped by allocated rewards. Rewards are claimed per wallet; refunds are available only when this wallet has a recorded refund.</p>
            </article>

            <article className="details-card account-card">
              <div className="details-heading">
                <div>
                  <span className="mini-label">POOL LIFECYCLE</span>
                  <h3>{pool ? phases[pool.phase] ?? "Unknown" : "Loading pool…"}</h3>
                </div>
                <span className="chain-mark">{pool ? `W${pool.window}` : "—"}</span>
              </div>
              <div className="account-stats">
                <div><span className="mini-label">MARKET CAP / TARGET</span><strong>{pool ? `${formatTon(marketCap)} TON · ${formatUsdtFromTon(marketCap, tonUsdPrice)} / ${formatTon(graduationThreshold(pool.tier))} TON · ${formatUsdtFromTon(graduationThreshold(pool.tier), tonUsdPrice)}` : "—"}</strong></div>
                <div><span className="mini-label">HOLD GATE</span><strong>{pool ? `${pool.holdAccumSec}s · ${pool.buySeq - pool.closedAfterBuySeq} buys` : "—"}</strong></div>
                <div><span className="mini-label">GRADUATION FEE</span><strong>{pool ? `${formatTon(pool.graduationFeePaid)} TON` : "—"}</strong></div>
                <div><span className="mini-label">TON LOCKED FOR LIQUIDITY</span><strong>{pool ? `${formatTon(pool.lockedTon)} TON` : "—"}</strong></div>
                <div><span className="mini-label">TOKEN LIQUIDITY DEPOSIT</span><strong>{pool ? formatTokens(pool.graduationTokenDeposit) : "—"}</strong></div>
                <div><span className="mini-label">TON DEPOSIT SENT</span><strong>{pool ? pool.tonDepositSent ? "Yes" : "No" : "—"}</strong></div>
                <div><span className="mini-label">TOKEN DEPOSIT SENT</span><strong>{pool ? pool.tokenDepositSent ? "Yes" : "No" : "—"}</strong></div>
                <div><span className="mini-label">ESCROW BURN SENT</span><strong>{pool ? pool.escrowBurnSent ? "Yes" : "No" : "—"}</strong></div>
                <div><span className="mini-label">LP LOCKED</span><strong>{pool ? pool.lpLocked ? "Yes" : "No" : "—"}</strong></div>
                <div><span className="mini-label">JETTON MASTER GRADUATED</span><strong>{pool ? pool.minterGraduated ? "Yes" : "No" : "—"}</strong></div>
              </div>
              <div className="account-actions">
                {pool?.phase === 3 ? (
                  <button
                    className="button-primary"
                    onClick={() => void runPoolAction("retry graduation")}
                    disabled={!wallet || !onTestnet || walletBusy}
                  >
                    {walletBusy ? "Check your wallet…" : "Retry graduation"}
                  </button>
                ) : (
                  <button
                    className="button-primary"
                    onClick={() => void runPoolAction("graduate")}
                    disabled={!wallet || !onTestnet || !pool || pool.phase >= 3 || marketCap < (pool ? graduationThreshold(pool.tier) : 0n) || walletBusy}
                  >
                    {walletBusy ? "Check your wallet…" : "Trigger graduation"}
                  </button>
                )}
                {pool?.tier === 3 && isTestWithdrawalWallet && (
                  <button
                    className="button-secondary"
                    onClick={() => void withdrawAllTestTon()}
                    disabled={!onTestnet || withdrawBusy}
                  >
                    {withdrawBusy ? "Check your wallet…" : "Withdraw all test TON"}
                  </button>
                )}
              </div>
              {pool?.tier === 3 && isTestWithdrawalWallet && (
                <>
                  <p className="trade-note">
                    Withdraws the entire TON balance from this pool, at any lifecycle stage, to {TEST_TON_WITHDRAWAL_ADDRESS}. This can interrupt trading, refunds, and rewards.
                  </p>
                  {withdrawError && <p className="inline-alert" role="alert">{withdrawError}</p>}
                  {withdrawMessage && <p className="inline-success" role="status">{withdrawMessage}</p>}
                </>
              )}
              {pool?.phase === 3 && (
                <p className="trade-note">Graduation is in progress. Retry resumes any pending token burn or DeDust deposits.</p>
              )}
              {pool?.phase === 4 && (
                <p className="trade-note">Graduated pools no longer accept curve buys or sells. Tokens can be transferred; LP remains locked.</p>
              )}
            </article>

            <article className="details-card account-card">
              <div className="details-heading">
                <div>
                  <span className="mini-label">TOKEN WALLET</span>
                  <h3>{walletState?.graduated ? "Graduated token" : "Transfer or burn"}</h3>
                </div>
                <span className="chain-mark">RUG</span>
              </div>
              {pool?.phase === 4 ? (
                <>
                  <label className="mini-label amount-label" htmlFor="transfer-amount">TRANSFER AMOUNT</label>
                  <div className="amount-box compact-amount">
                    <input id="transfer-amount" type="number" min="0" step="any" value={transferAmount} onChange={(event) => setTransferAmount(event.target.value)} />
                    <span className="amount-currency">RUG</span>
                  </div>
                  <label className="mini-label amount-label" htmlFor="transfer-destination">RECIPIENT ADDRESS</label>
                  <input
                    className="text-input"
                    id="transfer-destination"
                    value={transferDestination}
                    onChange={(event) => setTransferDestination(event.target.value)}
                    placeholder="TON wallet address"
                  />
                  <div className="account-actions">
                    <button className="button-secondary" onClick={() => void transferTokens()} disabled={!wallet || !onTestnet || !walletState || walletState.operationPending || walletBusy}>Transfer</button>
                    <input className="burn-input" type="number" min="0" step="any" aria-label="Token amount to burn" value={burnAmount} onChange={(event) => setBurnAmount(event.target.value)} />
                    <button className="button-secondary" onClick={() => void burnTokens()} disabled={!wallet || !onTestnet || !walletState?.graduated || walletState.operationPending || walletBusy}>Burn</button>
                  </div>
                  {!walletState?.graduated && <p className="trade-note">This wallet must first sync its graduated status with the token master before burning.</p>}
                </>
              ) : (
                <p className="details-copy">Direct token transfers are locked before graduation; sell through the pool instead. The burn action becomes available once this token wallet is marked graduated.</p>
              )}
            </article>
          </div>
          {(error || message) && (
            <div className="account-feedback" aria-live="polite">
              {error && <p className="inline-alert" role="alert">{error}</p>}
              {message && <p className="inline-success" role="status">{message}</p>}
            </div>
          )}
        </section>

        <section className="market-section" id="chart">
          <div className="section-heading">
            <div>
              <span className="eyebrow">LIVE ON-CHAIN CHART</span>
              <h2>Market cap over time.</h2>
            </div>
            <p>Live spot market cap and sell-floor levels come from the pool contract. Samples are saved in this browser by pool address.</p>
          </div>

          <div className="market-grid">
            <article className="chart-card" aria-label="Live market cap chart">
              <div className="chart-card-heading">
                <div>
                  <span className="mini-label">SPOT MARKET CAP</span>
                  <strong>
                    {pool && marketCap > 0n
                      ? `${formatTon(marketCap)} TON · ${formatUsdtFromTon(marketCap, tonUsdPrice)}`
                      : pool && pool.phase >= 3
                        ? phases[pool.phase]
                        : "Waiting for contract…"}
                  </strong>
                </div>
                <div className="chart-controls">
                  <span className="chart-live"><i /> Updating every 20 sec</span>
                  <button
                    className="refresh-button"
                    onClick={() => void refresh()}
                    disabled={refreshing}
                    aria-label="Refresh chart data"
                  >
                    {refreshing ? "…" : "↻"}
                  </button>
                </div>
              </div>
              <div className="chart-plot">
                <div className="chart-y-labels">
                  <span>{chartHistory.length ? `${formatTonValue(chartCeiling)} TON · ${formatUsdtFromTon(toNano(String(Math.round(chartCeiling))), tonUsdPrice)}` : "—"}</span>
                  <span>{chartHistory.length ? `${formatTonValue(chartFloor)} TON · ${formatUsdtFromTon(toNano(String(Math.round(chartFloor))), tonUsdPrice)}` : "—"}</span>
                </div>
                <svg viewBox="0 0 720 230" preserveAspectRatio="none" role="img" aria-label="Market cap snapshots since opening this page">
                  <defs>
                    <linearGradient id="chart-fill" x1="0" x2="0" y1="0" y2="1">
                      <stop offset="0%" stopColor="#bcf37c" stopOpacity=".24" />
                      <stop offset="100%" stopColor="#bcf37c" stopOpacity="0" />
                    </linearGradient>
                  </defs>
                  {[40, 90, 140, 190].map((y) => (
                    <line key={y} x1="0" x2="720" y1={y} y2={y} className="chart-gridline" />
                  ))}
                  {chartArea && <path d={chartArea} fill="url(#chart-fill)" />}
                  {chartFloorLines.map(({ value, y, active, label }) => (
                    <g key={value} aria-label={label}>
                      <line
                        x1="0"
                        x2="720"
                        y1={y}
                        y2={y}
                        className={`chart-floor-line${active ? " active" : ""}`}
                      />
                      <text x="714" y={y - 4} className="chart-floor-label">{label}</text>
                    </g>
                  ))}
                  {chartLine && <path d={chartLine} className="chart-line" />}
                  {chartCoordinates.length > 0 && (
                    <circle
                      cx={chartCoordinates[chartCoordinates.length - 1].x}
                      cy={chartCoordinates[chartCoordinates.length - 1].y}
                      r="4"
                      className="chart-point"
                    />
                  )}
                  {chartCoordinates.length === 0 && (
                    <text x="360" y="115" textAnchor="middle" className="chart-empty">
                      {pool && pool.phase >= 3
                        ? "Graduated pool has no active market-cap data"
                        : "Waiting for first on-chain sample"}
                    </text>
                  )}
                </svg>
              </div>
              <div className="chart-x-labels">
                <span>{chartStartTime}</span>
                <span>Now</span>
              </div>
              <div className="chart-footnote">
                <span>On-chain samples · browser history per pool</span>
                <span>{chartHistory.length} snapshots</span>
              </div>
            </article>

            <aside className="details-card" id="about">
              <div className="details-heading">
                <div>
                  <span className="mini-label">POOL DETAILS</span>
                  <h3>Built on-chain.</h3>
                </div>
                <span className="chain-mark">TON</span>
              </div>
              <p className="details-copy">
                Inspect the live contracts behind this test launch. Nothing here is sourced from the simulator.
              </p>
              <dl className="address-list">
                <div>
                  <dt>Launch pool</dt>
                  <dd><a href={tonViewerUrl} target="_blank" rel="noreferrer">{shortenedAddress(activePoolAddress.toString())}<span>↗</span></a></dd>
                </div>
                <div>
                  <dt>Jetton master</dt>
                  <dd><a href={minterUrl} target="_blank" rel="noreferrer">{shortenedAddress(activeMinterAddress.toString())}<span>↗</span></a></dd>
                </div>
                <div>
                  <dt>Launch factory</dt>
                  <dd>{pool ? <a href={`https://testnet.tonviewer.com/${pool.factoryAddress}`} target="_blank" rel="noreferrer">{shortenedAddress(pool.factoryAddress.toString())}<span>↗</span></a> : "—"}</dd>
                </div>
                <div>
                  <dt>Escrow</dt>
                  <dd>{pool ? <a href={`https://testnet.tonviewer.com/${pool.escrowAddress}`} target="_blank" rel="noreferrer">{shortenedAddress(pool.escrowAddress.toString())}<span>↗</span></a> : "—"}</dd>
                </div>
                <div>
                  <dt>LP locker</dt>
                  <dd>{pool ? <a href={`https://testnet.tonviewer.com/${pool.lockerAddress}`} target="_blank" rel="noreferrer">{shortenedAddress(pool.lockerAddress.toString())}<span>↗</span></a> : "—"}</dd>
                </div>
                <div>
                  <dt>Treasury</dt>
                  <dd>{pool ? <a href={`https://testnet.tonviewer.com/${pool.treasuryAddress}`} target="_blank" rel="noreferrer">{shortenedAddress(pool.treasuryAddress.toString())}<span>↗</span></a> : "—"}</dd>
                </div>
                <div>
                  <dt>Your wallet</dt>
                  <dd>{walletAddress ? shortenedAddress(walletAddress.toString()) : "Not connected"}</dd>
                </div>
                <div>
                  <dt>Graduation target</dt>
                  <dd>{pool ? `${formatTon(graduationThreshold(pool.tier))} TON · ${formatUsdtFromTon(graduationThreshold(pool.tier), tonUsdPrice)} market cap` : "—"}</dd>
                </div>
                <div>
                  <dt>Progress to target</dt>
                  <dd>{graduationProgress.toFixed(2)}%</dd>
                </div>
              </dl>
              <div className="testnet-callout">
                <span className="callout-icon">i</span>
                <p>Testnet token only. The pool uses placeholder metadata and mock DeDust contracts; it is not a real exchange listing.</p>
              </div>
            </aside>
          </div>
        </section>
      </main>

      <footer className="site-footer">
        <a className="footer-brand" href="#top">RUGDEX <span>ON TON</span></a>
        <span>Independent testnet interface · No simulator connection</span>
        <a href={tonViewerUrl} target="_blank" rel="noreferrer">View pool on Tonviewer ↗</a>
      </footer>
    </div>
  );
}

export default App;
