import "./polyfills";
import React from "react";
import ReactDOM from "react-dom/client";
import { THEME, TonConnectUIProvider } from "@tonconnect/ui-react";
import App from "./App";
import "./styles.css";

const manifestUrl = new URL(
  `${import.meta.env.BASE_URL}tonconnect-manifest.json`,
  window.location.origin,
).toString();

ReactDOM.createRoot(document.getElementById("root")!).render(
  <React.StrictMode>
    <TonConnectUIProvider
      manifestUrl={manifestUrl}
      uiPreferences={{
        theme: THEME.DARK,
        borderRadius: "s",
        colorsSet: {
          [THEME.DARK]: {
            connectButton: { background: "#bcf37c", foreground: "#10170f" },
            accent: "#bcf37c",
          },
        },
      }}
    >
      <App />
    </TonConnectUIProvider>
  </React.StrictMode>,
);
