import type { MetadataRoute } from "next";

// A complement, not an authorisation: every page also asks for a session and a link.
export default function robots(): MetadataRoute.Robots {
  return { rules: { userAgent: "*", disallow: "/" } };
}
