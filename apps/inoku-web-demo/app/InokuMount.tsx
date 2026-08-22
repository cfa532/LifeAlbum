"use client";

import { useEffect } from "react";

export default function InokuMount() {
  useEffect(() => {
    const script = document.createElement("script");
    script.type = "module";
    script.src = "/inoku/inoku.js";
    document.body.appendChild(script);

    return () => script.remove();
  }, []);

  return <div id="inoku-app" suppressHydrationWarning />;
}
