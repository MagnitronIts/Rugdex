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

  return (
    <main className="shell">
      <header className="topbar">
        <a className="brand" href="#top">
          <span className="brand-mark">R</span>
          <span>Rugdex</span>
        </a>
        <TonConnectButton />
      </header>

      <section className="hero" id="top">
        <div className="eyebrow"><span className="dot" /> TON TESTNET · MOCK DEDUST</div>
        <h1>Try the launch pool.</h1>
        <p className="intro">
          This is a test-only token pool. Connect a testnet wallet to view the
          pool and make a small buy.
        </p>
        <div className="warning">
          Testnet tokens only. These tokens have no real value. Never enter a
          mainnet wallet transaction here.
        </div>
      </section>

      <section className="stats" aria-label="Pool statistics">
        <article className="stat">
          <span>Pool status</span>
          <strong>{pool ? phases[pool.phase] ?? "Unknown" : "Loading..."}</strong>
        </article>
        <article className="stat">
          <span>Test tier</span>
          <strong>{pool?.tier === 3 ? "Small seed" : pool ? `Tier ${pool.tier}` : "—"}</strong>
        </article>
        <article className="stat">
          <span>TON in pool</span>
          <strong>{pool ? `${formatTon(pool.tonReserve)} TON` : "—"}</strong>
        </article>
        <article className="stat">
          <span>Spot market cap</span>
          <strong>{pool ? `${formatTon(marketCap)} TON` : "—"}</strong>
        </article>
        <article className="stat">
          <span>Pool token reserve</span>
          <strong>{pool ? formatTokens(pool.tokenReserve) : "—"}</strong>
        </article>
      </section>

      <section className="trade-grid">
        <article className="card trade-card">
          <div className="card-heading">
            <div>
              <span className="eyebrow">BUY</span>
              <h2>Get test tokens</h2>
            </div>
            <button
              className="icon-button"
              onClick={() => void refresh()}
              disabled={refreshing}
              aria-label="Refresh pool"
            >
              {refreshing ? "…" : "↻"}
            </button>
          </div>

          <label className="field-label" htmlFor="buy-amount">
            Amount to buy
          </label>
          <div className="amount-input">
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
              }}
            />
            <span>TON</span>
          </div>
          <p className="helper">
            0.1–1 TON per buy. The wallet request includes 0.25 TON for
            transaction gas; unused gas is returned by the contract.
          </p>

          {quote !== null && (
            <div className="quote">
              <span>Estimated output (1% slippage protection)</span>
              <strong>{formatTokens((quote * 9_900n) / 10_000n)} tokens minimum</strong>
            </div>
          )}

          {!wallet && (
            <p className="helper">Connect a wallet to make a testnet buy.</p>
          )}
          {wallet && !onTestnet && (
            <p className="error">Switch your wallet to TON testnet before trading.</p>
          )}
          <div className="button-row">
            <button className="secondary-button" onClick={() => void getQuote()}>
              Get quote
            </button>
            <button
              className="primary-button"
              onClick={() => void buy()}
              disabled={!wallet || !onTestnet || quote === null || loading}
            >
              {loading ? "Waiting for wallet..." : "Buy tokens"}
            </button>
          </div>
          {message && <p className="success" role="status">{message}</p>}
          {error && <p className="error" role="alert">{error}</p>}
        </article>

        <article className="card details-card">
          <span className="eyebrow">ON-CHAIN DETAILS</span>
          <h2>Current test launch</h2>
          <dl>
            <div>
              <dt>Pool</dt>
              <dd><a href={tonViewerUrl} target="_blank" rel="noreferrer">{shortenedAddress(POOL_ADDRESS.toString())}</a></dd>
            </div>
            <div>
              <dt>Jetton master</dt>
              <dd><a href={minterUrl} target="_blank" rel="noreferrer">{shortenedAddress(MINTER_ADDRESS.toString())}</a></dd>
            </div>
            <div>
              <dt>Connected wallet</dt>
              <dd>{walletAddress ? shortenedAddress(walletAddress) : "Not connected"}</dd>
            </div>
            <div>
              <dt>Graduation threshold</dt>
              <dd>20 TON spot market cap</dd>
            </div>
          </dl>
          <p className="helper">
            This launch uses placeholder token metadata and DeDust mock
            contracts. It is not a real exchange listing.
          </p>
        </article>
      </section>

      <footer>
        <span>Rugdex testnet demo</span>
        <a href={tonViewerUrl} target="_blank" rel="noreferrer">View pool in Tonviewer ↗</a>
      </footer>
    </main>
  );
}

export default App;
