import type { Metadata } from "next";
import "./globals.css";

export const metadata: Metadata = {
  title: "LeDrive — Your life, kept close",
  description:
    "Interactive Phase I demo for the LeDrive app and LifeDrive storage experience.",
};

export default function RootLayout({ children }: Readonly<{ children: React.ReactNode }>) {
  return (
    <html lang="en">
      <body>{children}</body>
    </html>
  );
}
