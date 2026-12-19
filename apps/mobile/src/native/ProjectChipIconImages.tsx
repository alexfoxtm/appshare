import type { ProjectIconColor } from "@t3tools/contracts";
import * as Effect from "effect/Effect";
import * as Schema from "effect/Schema";
import { Atom } from "effect/reactivity";
import { useRef, useSyncExternalStore } from "react";
import { Platform, View } from "react-native";
import Svg, { Rect, Text } from "react-native-svg";
import { useResolveClassNames } from "uniwind";

import { countGlyphs, projectIconColorClassNames, type ProjectIconGlyph } from "../lib/projectIcon";
import { createProjectGlyphTiles, type ProjectGlyphTile } from "./projectGlyphTiles";

const TILE_SIZE = 48;
// The atom family is the glyph cache; idle entries are released instead of living for the process.
const GLYPH_ATOM_IDLE_TTL_MS = 5 * 60_000;

const glyphTiles = createProjectGlyphTiles<ProjectIconGlyph>();
let pendingTiles: ReadonlyArray<ProjectGlyphTile<ProjectIconGlyph>> = [];
const listeners = new Set<() => void>();

export function projectGlyphKey(glyph: ProjectIconGlyph): string {
  return JSON.stringify(
    glyph.kind === "emoji" ? ["emoji", glyph.emoji] : ["monogram", glyph.text, glyph.color],
  );
}

function decodeGlyphKey(key: string): ProjectIconGlyph {
  const [kind, text, color] = JSON.parse(key) as [string, string, ProjectIconColor];
  return kind === "emoji" ? { kind: "emoji", emoji: text } : { kind: "monogram", text, color };
}

function rasterize(key: string): Promise<string> {
  const { tile, joined } = glyphTiles.begin(key, decodeGlyphKey(key));
  if (!joined) {
    pendingTiles = [...pendingTiles, tile];
    queueMicrotask(notify);
  }
  return tile.promise;
}

function finish(tile: ProjectGlyphTile<ProjectIconGlyph>, base64: string | undefined) {
  glyphTiles.settle(
    tile.key,
    base64
      ? { status: "resolved", uri: `data:image/png;base64,${base64.replace(/\s/g, "")}` }
      : { status: "rejected" },
  );
  pendingTiles = pendingTiles.filter((pending) => pending !== tile);
  notify();
}

function notify() {
  for (const listener of listeners) listener();
}

function subscribe(listener: () => void) {
  listeners.add(listener);
  return () => listeners.delete(listener);
}

class ProjectGlyphRasterizeError extends Schema.TaggedError<ProjectGlyphRasterizeError>()(
  "ProjectGlyphRasterizeError",
  { key: Schema.String, cause: Schema.Defect() },
) {
  override get message(): string {
    return `Could not rasterize the project glyph ${this.key}.`;
  }
}

export const projectGlyphImageAtom = Atom.family((key: string) =>
  Atom.make(
    Effect.tryPromise({
      try: () => rasterize(key),
      catch: (cause) => new ProjectGlyphRasterizeError({ key, cause }),
    }),
  ).pipe(
    Atom.setIdleTTL(GLYPH_ATOM_IDLE_TTL_MS),
    Atom.withLabel(`mobile-project-glyph-image:${key}`),
  ),
);

export function ProjectChipIconRasterizer() {
  const pending = useSyncExternalStore(subscribe, () => pendingTiles);
  return pending.map((tile) => <GlyphCapture key={tile.key} tile={tile} />);
}

function captureTile(svg: Svg, tile: ProjectGlyphTile<ProjectIconGlyph>) {
  try {
    svg.toDataURL(
      (base64?: string) => finish(tile, base64),
      Platform.OS === "ios" ? { width: TILE_SIZE, height: TILE_SIZE } : undefined,
    );
  } catch {
    finish(tile, undefined);
  }
}

function GlyphCapture(props: { readonly tile: ProjectGlyphTile<ProjectIconGlyph> }) {
  const started = useRef(false);
  const capture = (svg: Svg | null) => {
    if (!svg || started.current) return;
    started.current = true;
    requestAnimationFrame(() => captureTile(svg, props.tile));
  };
  return (
    <View
      pointerEvents="none"
      style={{ position: "absolute", left: -TILE_SIZE * 4, top: 0, opacity: 0 }}
    >
      <Svg ref={capture} width={TILE_SIZE} height={TILE_SIZE}>
        {props.tile.glyph.kind === "emoji" ? (
          <Text
            x={TILE_SIZE / 2}
            y={TILE_SIZE * 0.8}
            textAnchor="middle"
            fontSize={TILE_SIZE * 0.8}
          >
            {props.tile.glyph.emoji}
          </Text>
        ) : (
          <MonogramTile text={props.tile.glyph.text} color={props.tile.glyph.color} />
        )}
      </Svg>
    </View>
  );
}

function MonogramTile(props: { readonly text: string; readonly color: ProjectIconColor }) {
  const classNames = projectIconColorClassNames(props.color);
  const background = useResolveClassNames(classNames.background);
  const foreground = useResolveClassNames(`font-mono ${classNames.text}`);
  const fontSize = TILE_SIZE * (countGlyphs(props.text) === 1 ? 0.6 : 0.515625);
  return (
    <>
      <Rect
        width={TILE_SIZE}
        height={TILE_SIZE}
        rx={TILE_SIZE * 0.25}
        fill={String(background.backgroundColor)}
      />
      <Text
        x={TILE_SIZE / 2}
        y={TILE_SIZE / 2 + fontSize * 0.36}
        textAnchor="middle"
        fill={String(foreground.color)}
        fontFamily={typeof foreground.fontFamily === "string" ? foreground.fontFamily : undefined}
        fontWeight="700"
        fontSize={fontSize}
      >
        {props.text}
      </Text>
    </>
  );
}
