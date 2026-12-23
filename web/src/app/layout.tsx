import type { Metadata, Viewport } from "next";
import localFont from "next/font/local";
import { RegisterServiceWorker } from "@/components/RegisterServiceWorker";
import { TabBar } from "@/components/TabBar";
import { api, getMe } from "@/lib/server";
import "./globals.css";

// Overpass descends from Highway Gothic, the lettering of road signs.
// The files are kept in the repo (variable weight, OFL licence) so builds never depend on Google Fonts.
const overpass = localFont({
  src: "../fonts/overpass-latin-variable.woff2", variable: "--font-overpass", weight: "100 900", display: "swap",
});
// Accented letters and the rupee sign. The range keeps browsers from using it for anything else.
const overpassExt = localFont({
  src: "../fonts/overpass-latin-ext-variable.woff2", variable: "--font-overpass-ext", weight: "100 900", display: "swap",
  preload: false, adjustFontFallback: false,
  declarations: [{ prop: "unicode-range", value: "U+0100-02BA, U+02BD-02C5, U+02C7-02CC, U+02CE-02D7, U+02DD-02FF, U+0304, U+0308, U+0329, U+1D00-1DBF, U+1E00-1E9F, U+1EF2-1EFF, U+2020, U+20A0-20AB, U+20AD-20C4, U+2113, U+2C60-2C7F, U+A720-A7FF" }],
});

export const metadata: Metadata = {
  metadataBase: new URL(process.env.NEXT_PUBLIC_SITE_URL ?? "http://localhost:3000"),
  title: { default: "Seat Lock: Pune to Vidarbha carpools", template: "%s · Seat Lock" },
  description: "Share the cost of the drive between Pune and Nagpur, Wardha or Chandrapur. Every seat is locked with a small UPI advance.",
  applicationName: "Seat Lock",
  appleWebApp: { capable: true, title: "Seat Lock", statusBarStyle: "default" },
  formatDetection: { telephone: false },
};

export const viewport: Viewport = {
  themeColor: "#f2f4f1",
  width: "device-width",
  initialScale: 1,
  viewportFit: "cover", // lets us pad for the notch and home indicator ourselves
};

export default async function RootLayout({ children }: { children: React.ReactNode }) {
  const me = await getMe();
  const unread = me ? await api<{ unread: number }>("/me/notifications").then((r) => r.unread).catch(() => 0) : 0;
  return (
    <html lang="en-IN" className={`${overpass.variable} ${overpassExt.variable}`}>
      <body className="min-h-dvh font-sans antialiased">
        <div className="site-content mx-auto min-h-dvh max-w-md px-4" style={{ paddingTop: "var(--safe-top)" }}>
          {children}
        </div>
        <TabBar unread={unread} />
        <RegisterServiceWorker />
      </body>
    </html>
  );
}
