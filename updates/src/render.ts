// The Sparkle feed, the changelog page and its JSON, all built from the releases on GitHub.

import { marked } from "marked";
import type { Config } from "./config.ts";
import type { Release } from "./github.ts";

export function notesHtml(release: Release): string {
  // Notes are written by whoever publishes a release, in Markdown, HTML or both.
  return marked.parse(release.notes, { async: false, gfm: true }) as string;
}

const xml = (text: string): string =>
  text.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;").replace(/'/g, "&apos;");

const cdata = (text: string): string => `<![CDATA[${text.replace(/]]>/g, "]]]]><![CDATA[>")}]]>`;

export function appcast(config: Config, releases: Release[]): string {
  const items = releases.slice(0, config.feedLimit).map((release) => {
    const url = (name: string) => `${config.publicUrl}/${encodeURIComponent(name)}`;
    const deltas = release.deltas.length
      ? `
      <sparkle:deltas>${release.deltas
        .map(
          (delta) => `
        <enclosure url="${xml(url(delta.name))}" sparkle:deltaFrom="${xml(delta.fromBuild)}" length="${delta.length}" type="application/octet-stream" sparkle:edSignature="${xml(delta.edSignature)}"/>`,
        )
        .join("")}
      </sparkle:deltas>`
      : "";
    const minimum = release.minimumSystemVersion
      ? `
      <sparkle:minimumSystemVersion>${xml(release.minimumSystemVersion)}</sparkle:minimumSystemVersion>`
      : "";
    return `
    <item>
      <title>${xml(release.title)}</title>
      <pubDate>${new Date(release.publishedAt).toUTCString()}</pubDate>
      <sparkle:version>${xml(release.build)}</sparkle:version>
      <sparkle:shortVersionString>${xml(release.version)}</sparkle:shortVersionString>${minimum}
      <link>${xml(`${config.publicUrl}/changelog#${release.version}`)}</link>
      <description>${cdata(notesHtml(release))}</description>
      <enclosure url="${xml(url(release.archive.name))}" length="${release.archive.length}" type="application/x-apple-diskimage" sparkle:edSignature="${xml(release.archive.edSignature)}"/>${deltas}
    </item>`;
  });
  return `<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <channel>
    <title>${xml(config.appName)}</title>
    <link>${xml(config.siteUrl)}</link>${items.join("")}
  </channel>
</rss>
`;
}

export function changelogJson(config: Config, releases: Release[]) {
  return {
    app: config.appName,
    latest: releases[0]?.version ?? null,
    download: releases[0] ? `${config.publicUrl}/${config.appName}.dmg` : null,
    releases: releases.map((release) => ({
      version: release.version,
      build: release.build,
      title: release.title,
      publishedAt: release.publishedAt,
      minimumSystemVersion: release.minimumSystemVersion || null,
      prerelease: release.prerelease,
      download: `${config.publicUrl}/${encodeURIComponent(release.archive.name)}`,
      size: release.archive.length,
      notesHtml: notesHtml(release),
      notesMarkdown: release.notes,
    })),
  };
}

const html = (text: string): string => xml(text);

export function changelogPage(config: Config, releases: Release[]): string {
  const date = new Intl.DateTimeFormat("en", { dateStyle: "long", timeZone: "UTC" });
  const entries = releases.length
    ? releases
        .map(
          (release) => `
    <article id="${html(release.version)}">
      <header>
        <h2>${html(release.title)}</h2>
        <p class="meta"><time datetime="${html(release.publishedAt)}">${date.format(new Date(release.publishedAt))}</time> · ${html(release.version)}</p>
      </header>
      <div class="notes">${notesHtml(release)}</div>
    </article>`,
        )
        .join("")
    : `<p class="meta">No releases yet.</p>`;
  return `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${html(config.appName)} · Release notes</title>
<link rel="alternate" type="application/json" href="${html(config.publicUrl)}/changelog.json">
<style>
  :root { --papel:#F7F6F1; --superficie:#FDFDFA; --pedra-clara:#E3DFD3; --pedra:#6E675A; --tinta:#33322E; --musgo:#5F7233; color-scheme: light dark; }
  @media (prefers-color-scheme: dark) { :root { --papel:#1D1E1C; --superficie:#262724; --pedra-clara:#3A3A35; --pedra:#A39E90; --tinta:#ECEBE4; --musgo:#B0C26A; } }
  * { box-sizing: border-box; }
  body { margin: 0; background: var(--papel); color: var(--tinta); font: 15px/1.6 -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; }
  main { max-width: 680px; margin: 0 auto; padding: 56px 24px 96px; }
  h1 { font-size: 28px; margin: 0 0 4px; }
  h1 a { color: inherit; text-decoration: none; }
  .lede { color: var(--pedra); margin: 0 0 40px; }
  article { background: var(--superficie); border: 1px solid var(--pedra-clara); border-radius: 14px; padding: 24px 28px; margin-bottom: 20px; }
  h2 { font-size: 18px; margin: 0; }
  .meta { color: var(--pedra); font-size: 13px; margin: 2px 0 0; font-variant-numeric: tabular-nums; }
  .notes { margin-top: 12px; }
  .notes :first-child { margin-top: 0; }
  .notes :last-child { margin-bottom: 0; }
  a { color: var(--musgo); }
  :focus-visible { outline: 2px solid var(--musgo); outline-offset: 2px; border-radius: 6px; }
</style>
</head>
<body>
<main>
  <h1><a href="${html(config.siteUrl)}">${html(config.appName)}</a></h1>
  <p class="lede">Release notes</p>${entries}
</main>
</body>
</html>
`;
}
