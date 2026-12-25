import { useState } from "react";
import { adminSetPaywall, describeFailure, readPaywall } from "@/lib/admin";
import { rememberPaywall } from "@/lib/paywall";
import { useAsync } from "@/components/admin/useAsync";
import { Btn, MUTED, Note, Panel } from "@/components/admin/ui";

/** Turns the hard paywall on and off for everyone. */
export function PaywallPanel({ token }: { token: string }) {
  const { data, error, loading, reload } = useAsync<boolean>("paywall", readPaywall);
  const [busy, setBusy] = useState(false);
  const [failure, setFailure] = useState<string | null>(null);

  const flip = async () => {
    if (data === null) return;
    setBusy(true);
    setFailure(null);
    try {
      await adminSetPaywall(token, !data);
      // Read back rather than assumed: this screen reports what is stored.
      rememberPaywall(await readPaywall());
      reload();
    } catch (cause) {
      setFailure(describeFailure(cause));
    } finally {
      setBusy(false);
    }
  };

  return (
    <Panel
      title={data === null ? "Paywall" : `Paywall: ${data ? "on" : "off"}`}
      action={
        data === null ? (
          error ? (
            <Btn onClick={reload}>Try again</Btn>
          ) : undefined
        ) : (
          <Btn onClick={() => void flip()} disabled={busy || loading}>
            {busy ? "Saving…" : data ? "Turn off" : "Turn on"}
          </Btn>
        )
      }
    >
      <p style={{ margin: 0, fontSize: 13.5, lineHeight: 1.5, color: MUTED }}>
        {data === null
          ? loading
            ? "Reading…"
            : null
          : data
            ? "Visitors need an active trial or subscription before the app opens."
            : "Anyone can use the app. Existing subscriptions keep renewing until they are cancelled in Stripe or by the subscriber."}{" "}
        {data === null ? null : "A change reaches visitors the next time they load the site."}
      </p>
      {error ? <Note text={error} tone="danger" /> : null}
      {failure ? <Note text={failure} tone="danger" /> : null}
    </Panel>
  );
}
