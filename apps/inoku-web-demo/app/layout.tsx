import type { Metadata } from "next";
import "./globals.css";

export const metadata: Metadata = {
  title: "Inoku — Your life, kept close",
  description:
    "Interactive Phase I demo for the Inoku app and LifeDrive storage experience.",
};

export default function RootLayout({ children }: Readonly<{ children: React.ReactNode }>) {
  return (
    <html lang="en">
      <body>{children}</body>
    </html>
  );
}
