# Rugdex

Rugdex is a TON testnet launchpad and trading interface. It includes Tolk
contracts for launch pools, jettons, escrow, LP locking, and DeDust test mocks,
plus a React UI.

## Testnet UI

The GitHub Pages site is:

<https://magnitronits.github.io/Rugdex/>

The TON Connect manifest is served from
<https://magnitronits.github.io/Rugdex/tonconnect-manifest.json>.

To deploy the UI, push a change under `ui/` to `main`, or run the
**Deploy Rugdex testnet UI** workflow manually from the GitHub Actions tab.
The repository's Pages build source must be set to **GitHub Actions**.

To build the UI locally:

```sh
cd ui
npm ci
npm run build
```

## TON testnet contracts

The deployment scripts use the `rugdex-deploy` wallet configured in
`wallets.toml`. Its signing key is resolved through Acton's local keyring; do
not put mnemonic words or private keys in the repository or GitHub Actions.

Install Acton 1.2.1 as declared in `Acton.toml`, configure the local wallet
keyring, and fund the wallet with testnet TON. Then build and deploy:

```sh
acton build
acton script scripts/deploy-testnet.tolk --net testnet --explorer tonscan
```

The deploy script creates or reuses the DeDust mock factory, mock native vault,
and launchpad factory, then prints their addresses. To create the sample test
launch, pass the printed launchpad factory address:

```sh
acton script scripts/create-testnet-launch.tolk --net testnet --explorer tonscan <FACTORY_ADDRESS>
```

The browser UI has testnet contract addresses in `ui/src/App.tsx`; update those
after deploying a new factory or launch so the UI points at the intended
contracts. The sample launch script requires the factory's test profile to be
enabled.

## Development checks

```sh
acton check
acton test
cd ui && npm ci && npm run build
```

`acton check` and `acton test` operate on contracts locally. Only commands with
`--net testnet` broadcast transactions.
