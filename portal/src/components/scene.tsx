/// <reference types="next/image-types/global" />
import day from "@/assets/scene-day.webp";
import night from "@/assets/scene-night.webp";

/// The valley of the app's Home, still, at the top of the pages that welcome the person. It fades into the
/// background before any text starts, so no text is read over the picture. Decorative: nothing to announce.
export function Scene() {
  return (
    <picture className="scene">
      <source srcSet={night.src} media="(prefers-color-scheme: dark)" width={night.width} height={night.height} />
      <img src={day.src} alt="" width={day.width} height={day.height} fetchPriority="high" />
    </picture>
  );
}
