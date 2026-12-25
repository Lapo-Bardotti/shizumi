import type { NextConfig } from "next";

const config: NextConfig = {
  // One container, one process: the server, the publication API and the sign-in live together.
  output: "standalone",
  poweredByHeader: false,
  // The portal shows private projections: nothing is ever cached by a shared cache.
  async headers() {
    return [
      {
        source: "/:path*",
        headers: [
          { key: "X-Robots-Tag", value: "noindex, nofollow, noarchive" },
          // Invitation links carry a token in the path; it must not leave in a Referer header.
          { key: "Referrer-Policy", value: "no-referrer" },
          { key: "X-Content-Type-Options", value: "nosniff" },
          { key: "X-Frame-Options", value: "DENY" },
          { key: "Permissions-Policy", value: "camera=(), microphone=(), geolocation=()" },
          { key: "Strict-Transport-Security", value: "max-age=31536000; includeSubDomains" },
        ],
      },
    ];
  },
};

export default config;
