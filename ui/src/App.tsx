import { useCallback, useEffect, useMemo, useState } from "react";
import { Address, beginCell, fromNano, toNano } from "@ton/core";
import { TonClient } from "@ton/ton";
import {
  TonConnectButton,
  useTonConnectUI,
  useTonWallet,
} from "@tonconnect/ui-react";

const POOL_ADDRESS = Address.parse(
  "kQBLuYJVaZ_MUnab3bSSjoZHc47AYYCUrq4Yeulm-pUz-X5w",
);
const MINTER_ADDRESS = Address.parse(
  "kQDQoAwiGiFaOUVbdC-MCi9apcYU5M1awSQSnG2caZii8EF1",
);
const TESTNET_CHAIN = "-3";
const BUY_GAS = toNano("0.25");
const MAX_BUY = 1;
const endpoint = "https://testnet.toncenter.com/api/v2/jsonRPC";

const client = new TonClient({
  endpoint,
  ...(import.meta.env.VITE_TONCENTER_API_KEY
    ? { apiKey: import.meta.env.VITE_TONCENTER_API_KEY }
    : {}),
});

type PoolState = {
  phase: number;
  tier: number;
  window: number;
  tonReserve: bigint;
  tokenReserve: bigint;
  launchTime: number;
};

const phases = ["Locked", "Open", "Closed", "Graduating", "Graduated"];

function formatTon(amount: bigint): string {
  return Number(fromNano(amount)).toLocaleString(undefined, {
    maximumFractionDigits: 4,
  });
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
    client.runMethod(POOL_ADDRESS, "get_pool_state"),
    client.runMethod(POOL_ADDRESS, "get_spot_market_cap"),
  ]);
  const stack = stateResult.stack;
  const state: PoolState = {
    phase: stack.readNumber(),
    tier: stack.readNumber(),
    window: stack.readNumber(),
    tonReserve: stack.readBigNumber(),
    tokenReserve: stack.readBigNumber(),
    launchTime: 0,
  };
  stack.readBigNumber();
  stack.readBigNumber();
  stack.readBigNumber();
  state.launchTime = stack.readNumber();

  return { state, marketCap: marketCapResult.stack.readBigNumber() };
}

async function readBuyQuote(amount: bigint): Promise<bigint> {
  const result = await client.runMethod(POOL_ADDRESS, "get_quote_buy", [
    { type: "int", value: amount },
  ]);
  return result.stack.readBigNumber();
}

function App() {
  const wallet = useTonWallet();
  const [tonConnectUI] = useTonConnectUI();
  const [pool, setPool] = useState<PoolState | null>(null);
  const [marketCap, setMarketCap] = useState<bigint>(0n);
  const [buyAmount, setBuyAmount] = useState("0.1");
  const [quote, setQuote] = useState<bigint | null>(null);
  const [loading, setLoading] = useState(false);
  const [quoting, setQuoting] = useState(false);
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
      setMarketCap(current.marketCap);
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
    setQuoting(true);
    try {
      const amount = toNano(buyAmount);
      if (amount < toNano("0.1") || amount > toNano(String(MAX_BUY))) {
        throw new Error("Buy amount must be between 0.1 and 1 TON.");
      }
      const result = await readBuyQuote(amount);
      if (result === 0n) {
        throw new Error("This pool is not accepting buys right now.");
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
    if (!wallet || !onTestnet || quote === null) return;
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
  const graduationProgress =
    marketCap > 0n
      ? Math.min(Number((marketCap * 10_000n) / toNano("20")) / 100, 100)
      : 0;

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
          <a href="#launch">Explore</a>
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
              <a className="button-primary" href="#launch">
                Explore the launch <span aria-hidden="true">↘</span>
              </a>
              <a className="text-link" href={tonViewerUrl} target="_blank" rel="noreferrer">
                View on Tonviewer <span aria-hidden="true">↗</span>
              </a>
            </div>
            <div className="hero-assurance">
              <span className="assurance-icon">!</span>
              Testnet only. Tokens have no real-world value.
            </div>
          </div>

          <aside className="feature-card" aria-label="Live test pool summary">
            <div className="feature-card-glow" />
            <div className="feature-topline">
              <span className="live-label"><i /> LIVE ON-CHAIN</span>
              <button
                className="refresh-button"
                onClick={() => void refresh()}
                disabled={refreshing}
                aria-label="Refresh pool data"
                title="Refresh pool data"
              >
                {refreshing ? "…" : "↻"}
              </button>
            </div>
            <div className="token-emblem" aria-hidden="true">
              <span>R</span>
              <i className="emblem-orbit orbit-one" />
              <i className="emblem-orbit orbit-two" />
            </div>
            <div className="feature-title-row">
              <div>
                <span className="mini-label">RUGDEX · GENESIS POOL</span>
                <h2>First launch</h2>
              </div>
              <span className={`status-badge ${pool?.phase === 1 ? "is-open" : ""}`}>
                {pool ? phases[pool.phase] ?? "Unknown" : "Reading"}
              </span>
            </div>
            <div className="feature-market">
              <div>
                <span className="mini-label">SPOT MARKET CAP</span>
                <strong>
                  {pool ? <>{formatTon(marketCap)} <small>TON</small></> : "—"}
                </strong>
              </div>
              <a href={tonViewerUrl} target="_blank" rel="noreferrer" aria-label="Open pool in Tonviewer">↗</a>
            </div>
            <div className="progress-heading">
              <span>Graduation progress</span>
              <span>{graduationProgress.toFixed(2)}%</span>
            </div>
            <div className="progress-track">
              <span style={{ width: `${graduationProgress}%` }} />
            </div>
            <div className="progress-foot">
              <span>{pool ? `${formatTon(pool.tonReserve)} TON in pool` : "Loading pool…"}</span>
              <span>20 TON threshold</span>
            </div>
          </aside>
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

        <section className="market-section" id="launch">
          <div className="section-heading">
            <div>
              <span className="eyebrow">THE TEST LAUNCH</span>
              <h2>Trade the curve.</h2>
            </div>
            <p>Quotes and pool stats are read directly from the deployed testnet contracts.</p>
          </div>

          <div className="market-grid">
            <article className="trade-card" id="trade">
              <div className="trade-heading">
                <div>
                  <span className="mini-label">BUY FROM THE POOL</span>
                  <h3>Swap TON</h3>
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
                  onChange={(event) => {
                    setBuyAmount(event.target.value);
                    setQuote(null);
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
                    onClick={() => {
                      setBuyAmount(amount);
                      setQuote(null);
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
              <p className="trade-note">0.1–1 TON per buy · 1% slippage protection · 0.25 TON gas included</p>
              {!wallet && <p className="wallet-hint">Connect a testnet wallet to submit a buy.</p>}
              {wallet && !onTestnet && (
                <p className="inline-alert">Switch your wallet network to TON testnet before trading.</p>
              )}
              {error && <p className="inline-alert" role="alert">{error}</p>}
              {message && <p className="inline-success" role="status">{message}</p>}
              <div className="trade-actions">
                <button className="button-secondary" onClick={() => void getQuote()} disabled={quoting}>
                  {quoting ? "Quoting…" : "Get quote"}
                </button>
                <button
                  className="button-primary buy-button"
                  onClick={() => void buy()}
                  disabled={!wallet || !onTestnet || quote === null || loading}
                >
                  {loading ? "Check your wallet…" : "Buy test tokens"}
                  {!loading && <span aria-hidden="true">↗</span>}
                </button>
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
