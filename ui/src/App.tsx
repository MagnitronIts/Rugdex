import { useCallback, useEffect, useMemo, useState } from "react";
import { Address, beginCell, fromNano, toNano } from "@ton/core";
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
const TESTNET_CHAIN = "-3";
const BUY_GAS = toNano("0.25");
const MAX_BUY = 1;
const TOTAL_SUPPLY = 1_000_000_000n * 1_000_000_000n;
const GRADUATION_THRESHOLD = toNano("20");
const TON_API_ENDPOINT = "https://testnet.tonapi.io/v2/blockchain/accounts";

type PoolState = {
  phase: number;
  tier: number;
  window: number;
  tonReserve: bigint;
  tokenReserve: bigint;
  launchTime: number;
};

type ChartPoint = {
  timestamp: number;
  marketCap: bigint;
};

const phases = ["Locked", "Open", "Closed", "Graduating", "Graduated"];

type TonApiMethodResult = {
  success: boolean;
  exit_code: number;
  stack: { type: string; num?: string }[];
};

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null;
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
        (item.num === undefined || typeof item.num === "string"),
    )
  );
}

async function runGetMethod(method: string, args: bigint[] = []): Promise<bigint[]> {
  const query = new URLSearchParams();
  if (args.length > 0) {
    query.set(
      "args",
      args.map((value) => `0x${value.toString(16)}`).join(","),
    );
  }
  const queryString = args.length > 0 ? `?${query.toString()}` : "";
  const response = await fetch(
    `${TON_API_ENDPOINT}/${POOL_ADDRESS.toString()}/methods/${encodeURIComponent(method)}${queryString}`,
  );
  if (!response.ok) {
    const message =
      response.status === 429
        ? "TON testnet RPC is busy. Wait a few seconds and try again."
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
    if (item.type !== "num" || typeof item.num !== "string") {
      throw new Error("Contract returned an unsupported stack value.");
    }
    return BigInt(item.num);
  });
}

function formatTon(amount: bigint): string {
  return Number(fromNano(amount)).toLocaleString(undefined, {
    maximumFractionDigits: 4,
  });
}

function formatTonValue(amount: number): string {
  return amount.toLocaleString(undefined, { maximumFractionDigits: 4 });
}

function parseTonInput(value: string): bigint | null {
  if (!/^(?:\d+|\d*\.\d+)$/.test(value)) return null;
  try {
    return toNano(value);
  } catch {
    return null;
  }
}

function formatTokens(amount: bigint): string {
  return Number(fromNano(amount)).toLocaleString(undefined, {
    maximumFractionDigits: 2,
  });
}

function shortenedAddress(address: string): string {
  return `${address.slice(0, 8)}...${address.slice(-6)}`;
}

async function readPoolState(): Promise<{
  state: PoolState;
  marketCap: bigint;
}> {
  const [stateResult, marketCapResult] = await Promise.all([
    runGetMethod("get_pool_state"),
    runGetMethod("get_spot_market_cap"),
  ]);
  if (stateResult.length < 9 || marketCapResult.length < 1) {
    throw new Error("The pool returned incomplete state.");
  }
  const state: PoolState = {
    phase: Number(stateResult[0]),
    tier: Number(stateResult[1]),
    window: Number(stateResult[2]),
    tonReserve: stateResult[3],
    tokenReserve: stateResult[4],
    launchTime: Number(stateResult[8]),
  };

  return { state, marketCap: marketCapResult[0] };
}

async function readBuyQuote(amount: bigint): Promise<bigint> {
  const result = await runGetMethod("get_quote_buy", [amount]);
  if (result.length < 1) {
    throw new Error("The pool returned an empty buy quote.");
  }
  return result[0];
}

function App() {
  const wallet = useTonWallet();
  const [tonConnectUI] = useTonConnectUI();
  const [pool, setPool] = useState<PoolState | null>(null);
  const [marketCap, setMarketCap] = useState<bigint>(0n);
  const [chartHistory, setChartHistory] = useState<ChartPoint[]>([]);
  const [buyAmount, setBuyAmount] = useState("0.1");
  const [quote, setQuote] = useState<bigint | null>(null);
  const [loading, setLoading] = useState(false);
  const [quoting, setQuoting] = useState(false);
  const [confirmGraduation, setConfirmGraduation] = useState(false);
  const [refreshing, setRefreshing] = useState(false);
  const [message, setMessage] = useState("");
  const [error, setError] = useState("");

  const onTestnet = wallet?.account.chain === TESTNET_CHAIN;
  const tonViewerUrl = useMemo(
    () => `https://testnet.tonviewer.com/${POOL_ADDRESS.toString()}`,
    [],
  );
  const minterUrl = useMemo(
    () => `https://testnet.tonviewer.com/${MINTER_ADDRESS.toString()}`,
    [],
  );

  const refresh = useCallback(async () => {
    setRefreshing(true);
    setError("");
    try {
      const current = await readPoolState();
      setPool(current.state);
      if (current.marketCap > 0n) {
        setMarketCap(current.marketCap);
        setChartHistory((points) =>
          [
            ...points,
            { timestamp: Date.now(), marketCap: current.marketCap },
          ].slice(-60),
        );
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
  }, []);

  useEffect(() => {
    void refresh();
    const timer = window.setInterval(() => void refresh(), 20_000);
    return () => window.clearInterval(timer);
  }, [refresh]);

  const getQuote = async () => {
    setError("");
    setMessage("");
    setQuote(null);
    setConfirmGraduation(false);
    if (pool && pool.phase >= 3) {
      setError(
        pool.phase >= 4
          ? "This pool has graduated; the contract blocks further buys."
          : "This pool is graduating; the contract has stopped buys.",
      );
      return;
    }
    setQuoting(true);
    try {
      const amount = toNano(buyAmount);
      if (amount < toNano("0.1") || amount > toNano(String(MAX_BUY))) {
        throw new Error("Buy amount must be between 0.1 and 1 TON.");
      }
      const result = await readBuyQuote(amount);
      if (result === 0n) {
        throw new Error(
          "The contract returned no buy quote. The pool may have just graduated; refresh its state.",
        );
      }
      setQuote(result);
    } catch (cause) {
      setError(
        cause instanceof Error ? cause.message : "Could not get a buy quote.",
      );
    } finally {
      setQuoting(false);
    }
  };

  const buy = async () => {
    if (!wallet || !onTestnet || !isTradable || quote === null) return;
    if (willGraduate && !confirmGraduation) {
      setConfirmGraduation(true);
      return;
    }
    setLoading(true);
    setError("");
    setMessage("");
    try {
      const amount = toNano(buyAmount);
      const minTokensOut = (quote * 9_900n) / 10_000n;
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
            address: POOL_ADDRESS.toString(),
            amount: (amount + BUY_GAS).toString(),
            payload: body.toBoc().toString("base64"),
          },
        ],
      });
      setMessage("Transaction sent. Pool balances will refresh after confirmation.");
      setQuote(null);
      setConfirmGraduation(false);
      window.setTimeout(() => void refresh(), 5_000);
    } catch (cause) {
      setError(
        cause instanceof Error ? cause.message : "The wallet transaction failed.",
      );
    } finally {
      setLoading(false);
    }
  };

  const walletAddress = wallet?.account.address
    ? Address.parse(wallet.account.address).toString()
    : "";
  const isTradable = pool !== null && pool.phase < 3;
  const buyAmountCoins = parseTonInput(buyAmount);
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
    projectedMarketCap >= GRADUATION_THRESHOLD;
  const graduationProgress =
    pool !== null && pool.phase >= 3
      ? 100
      : marketCap > 0n
      ? Math.min(Number((marketCap * 10_000n) / toNano("20")) / 100, 100)
      : 0;
  const chartValues = chartHistory.map(({ marketCap: value }) =>
    Number(fromNano(value)),
  );
  const chartMin = Math.min(...chartValues);
  const chartMax = Math.max(...chartValues);
  const chartPadding = Math.max((chartMax - chartMin) * 0.2, chartMax * 0.08, 0.1);
  const chartFloor = Math.max(0, chartMin - chartPadding);
  const chartCeiling = chartMax + chartPadding;
  const chartCoordinates = chartValues.map((value, index) => {
    const x = chartValues.length === 1 ? 720 : (index / (chartValues.length - 1)) * 720;
    const y = 206 - ((value - chartFloor) / (chartCeiling - chartFloor)) * 166;
    return { x, y };
  });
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
              Explore token launches powered by transparent, on-chain liquidity
              curves. Start with the live Rugdex test pool.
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
                <span className="mini-label">LIVE TESTNET POOL</span>
                <h2>Swap TON</h2>
              </div>
              <div className="trade-token-mark">R</div>
            </div>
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
                  : "Get a quote to preview"}
              </span>
            </div>
            {projectedMarketCap !== null && (
              <div className={`quote-impact ${willGraduate ? "is-warning" : ""}`}>
                <span>Estimated post-buy market cap</span>
                <strong>{formatTon(projectedMarketCap)} TON</strong>
              </div>
            )}
            {willGraduate && (
              <p className="inline-alert" role="alert">
                This buy is estimated to cross the 20 TON graduation threshold. The curve will stop accepting buys afterward.
              </p>
            )}
            <p className="trade-note">20 TON graduation threshold · 1% slippage protection · 0.25 TON gas included</p>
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
            {error && <p className="inline-alert" role="alert">{error}</p>}
            {message && <p className="inline-success" role="status">{message}</p>}
            <div className="trade-actions">
              <button
                className="button-secondary"
                onClick={() => void getQuote()}
                disabled={quoting || !isTradable}
              >
                {quoting ? "Quoting…" : "Get quote"}
              </button>
              <button
                className="button-primary buy-button"
                onClick={() => void buy()}
                disabled={!wallet || !onTestnet || !isTradable || quote === null || loading}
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
          </article>
        </section>

        <section className="metrics-strip" aria-label="Live pool metrics">
          <div className="metric">
            <span className="mini-label">POOL STATUS</span>
            <strong>{pool ? phases[pool.phase] ?? "Unknown" : "Connecting…"}</strong>
          </div>
          <div className="metric">
            <span className="mini-label">TON RESERVE</span>
            <strong>{pool ? `${formatTon(pool.tonReserve)} TON` : "—"}</strong>
          </div>
          <div className="metric">
            <span className="mini-label">TOKEN RESERVE</span>
            <strong>{pool ? formatTokens(pool.tokenReserve) : "—"}</strong>
          </div>
          <div className="metric">
            <span className="mini-label">LAUNCH PROFILE</span>
            <strong>{pool?.tier === 3 ? "Test · Small seed" : pool ? `Tier ${pool.tier}` : "—"}</strong>
          </div>
          <div className="metrics-source">
            <span className="source-pulse" />
            Live contract data
            <span>·</span>
            TON testnet
          </div>
        </section>

        <section className="market-section" id="chart">
          <div className="section-heading">
            <div>
              <span className="eyebrow">LIVE ON-CHAIN CHART</span>
              <h2>Market cap over time.</h2>
            </div>
            <p>Snapshots are read directly from the pool contract while this page is open. No generated chart data.</p>
          </div>

          <div className="market-grid">
            <article className="chart-card" aria-label="Live market cap chart">
              <div className="chart-card-heading">
                <div>
                  <span className="mini-label">SPOT MARKET CAP</span>
                  <strong>
                    {pool && marketCap > 0n
                      ? `${formatTon(marketCap)} TON`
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
                  <span>{chartHistory.length ? `${formatTonValue(chartCeiling)} TON` : "—"}</span>
                  <span>{chartHistory.length ? `${formatTonValue(chartFloor)} TON` : "—"}</span>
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
                <span>Session chart · sampled from <code>get_spot_market_cap</code></span>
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
                  <dd><a href={tonViewerUrl} target="_blank" rel="noreferrer">{shortenedAddress(POOL_ADDRESS.toString())}<span>↗</span></a></dd>
                </div>
                <div>
                  <dt>Jetton master</dt>
                  <dd><a href={minterUrl} target="_blank" rel="noreferrer">{shortenedAddress(MINTER_ADDRESS.toString())}<span>↗</span></a></dd>
                </div>
                <div>
                  <dt>Your wallet</dt>
                  <dd>{walletAddress ? shortenedAddress(walletAddress) : "Not connected"}</dd>
                </div>
                <div>
                  <dt>Graduation target</dt>
                  <dd>20 TON market cap</dd>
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
