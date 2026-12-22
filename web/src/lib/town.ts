/**
 * The made-up town that every map on the site is a crop of. It is generated at
 * build time from fixed inputs, so it never changes between builds and never
 * depicts a real place.
 */
export type Point = readonly [number, number];
export interface Box {
  x: number;
  y: number;
  w: number;
  h: number;
}

export const WORLD: Box = { x: 0, y: 0, w: 2400, h: 1500 };

const SHORE: Point[] = [
  [1262, -60], [1225, 90], [1168, 230], [1158, 360], [1222, 500], [1230, 620],
  [1150, 750], [1096, 890], [1128, 1050], [1204, 1190], [1186, 1370], [1224, 1560],
];

/** Offsets of the grid streets from the town centre, in map units. */
const LONG = [-450, -338, -212, -98, 32, 150, 262, 392, 508, 634, 748, 872, 986, 1104];
const CROSS = [-560, -470, -392, -302, -226, -138, -56, 30, 108, 196, 276, 366, 446, 540, 622, 716, 800, 894, 980, 1070, 1160];
const CENTRE: Point = [1500, 400];
const NORTH_TILT = (-12 * Math.PI) / 180;
const SOUTH_TILT = (7 * Math.PI) / 180;

/** The avenue that separates the two street grids. */
const AVENUE: [Point, Point] = [[1040, 905], [2460, 470]];

const round = (n: number) => Math.round(n);

function place(u: number, v: number, tilt: number): Point {
  return [
    CENTRE[0] + u * Math.cos(tilt) - v * Math.sin(tilt),
    CENTRE[1] + u * Math.sin(tilt) + v * Math.cos(tilt),
  ];
}

/** A corner in the northern grid: street `i` crossing street `j`. */
export function corner(i: number, j: number): Point {
  const [x, y] = place(LONG[i]!, CROSS[j]!, NORTH_TILT);
  return [round(x), round(y)];
}

export function polyline(points: readonly Point[]): string {
  return points.map(([x, y], i) => `${i ? 'L' : 'M'}${round(x)} ${round(y)}`).join('');
}

/** Catmull-Rom through the points, written as cubic segments. */
function smooth(points: readonly Point[]): string {
  let d = `M${round(points[0]![0])} ${round(points[0]![1])}`;
  for (let i = 0; i < points.length - 1; i++) {
    const p0 = points[i - 1] ?? points[i]!;
    const p1 = points[i]!;
    const p2 = points[i + 1]!;
    const p3 = points[i + 2] ?? p2;
    const c1: Point = [p1[0] + (p2[0] - p0[0]) / 6, p1[1] + (p2[1] - p0[1]) / 6];
    const c2: Point = [p2[0] - (p3[0] - p1[0]) / 6, p2[1] - (p3[1] - p1[1]) / 6];
    d += `C${[...c1, ...c2, ...p2].map(round).join(' ')}`;
  }
  return d;
}

function shoreX(y: number): number {
  for (let i = 0; i < SHORE.length - 1; i++) {
    const [x1, y1] = SHORE[i]!;
    const [x2, y2] = SHORE[i + 1]!;
    if (y >= y1 && y <= y2) return x1 + ((x2 - x1) * (y - y1)) / (y2 - y1);
  }
  return 1200;
}

const avenueY = (x: number) =>
  AVENUE[0][1] +
  ((x - AVENUE[0][0]) * (AVENUE[1][1] - AVENUE[0][1])) / (AVENUE[1][0] - AVENUE[0][0]);

function streets(tilt: number, pick: (index: number) => boolean): string {
  const far = 1700;
  const along = LONG.filter((_, i) => pick(i)).map((u) => polyline([place(u, -far, tilt), place(u, far, tilt)]));
  const across = CROSS.filter((_, i) => pick(i)).map((v) => polyline([place(-far, v, tilt), place(far, v, tilt)]));
  return [...along, ...across].join('');
}

function parkCorners(): Point[] {
  return [corner(8, 8), corner(10, 8), corner(10, 11), corner(8, 11)];
}

/** mulberry32: a tiny seeded generator, so the footprints are stable. */
function seeded(seed: number): () => number {
  let state = seed;
  return () => {
    state = (state + 0x6d2b79f5) | 0;
    let t = Math.imul(state ^ (state >>> 15), 1 | state);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

function footprints(areas: readonly Box[]): string {
  let d = '';
  for (const tilt of [NORTH_TILT, SOUTH_TILT]) {
    const north = tilt === NORTH_TILT;
    const random = seeded(north ? 7 : 19);
    for (let i = 0; i < LONG.length - 1; i++) {
      for (let j = 0; j < CROSS.length - 1; j++) {
        const inPark = north && i >= 8 && i < 10 && j >= 8 && j < 11;
        const u0 = LONG[i]! + 13;
        const v0 = CROSS[j]! + 13;
        const width = LONG[i + 1]! - 13 - u0;
        const depth = CROSS[j + 1]! - 13 - v0;
        const lots = 2 + Math.floor(random() * 3);
        for (let lot = 0; lot < lots; lot++) {
          for (let row = 0; row < 2; row++) {
            const keep = random() > 0.2;
            const w = (width / lots) * (0.62 + random() * 0.28);
            const h = (depth / 2) * (0.55 + random() * 0.33);
            const u = u0 + (width / lots) * lot;
            const v = row ? v0 + depth - h : v0;
            if (!keep || inPark) continue;
            const pts = [place(u, v, tilt), place(u + w, v, tilt), place(u + w, v + h, tilt), place(u, v + h, tilt)];
            const inland = pts.every(([x, y]) => x > shoreX(y) + 34);
            const side = pts.every(([x, y]) => (north ? y < avenueY(x) - 18 : y > avenueY(x) + 18));
            const used = areas.some((a) => pts.some(([x, y]) => x > a.x - 5 && x < a.x + a.w + 5 && y > a.y - 5 && y < a.y + a.h + 5));
            if (!inland || !side || !used) continue;
            const p = pts.map(([x, y]) => [round(x), round(y)] as const);
            d += `M${p[0]![0]} ${p[0]![1]}`;
            for (let k = 1; k < 4; k++) d += `l${p[k]![0] - p[k - 1]![0]} ${p[k]![1] - p[k - 1]![1]}`;
            d += 'z';
          }
        }
      }
    }
  }
  return d;
}

export function buildTown(areas: readonly Box[]) {
  const shore = smooth(SHORE);
  const offset = (by: number) => smooth(SHORE.map(([x, y], i) => [x - by - (i % 3) * by * 0.12, y] as const));
  const [a0, a1] = AVENUE;
  return {
    land: `${shore}L2500 1560L2500 -60Z`,
    shore,
    depth: [40, 92, 160].map(offset),
    esplanade: smooth(SHORE.map(([x, y]) => [x + 20, y] as const)),
    avenue: polyline(AVENUE),
    northSide: `M900 -60H2500V${round(avenueY(2500))}L${a0[0]} ${a0[1]}L900 ${round(avenueY(900))}Z`,
    southSide: `M900 1560H2500V${round(avenueY(2500))}L${a1[0]} ${a1[1]}L900 ${round(avenueY(900))}Z`,
    north: { minor: streets(NORTH_TILT, (i) => i % 3 !== 1), major: streets(NORTH_TILT, (i) => i % 3 === 1) },
    south: { minor: streets(SOUTH_TILT, (i) => i % 3 !== 1), major: streets(SOUTH_TILT, (i) => i % 3 === 1) },
    park: `${polyline(parkCorners())}Z`,
    buildings: footprints(areas),
  };
}

/** Bar heights (0..1) shaped like speech: words with gaps, not a sine wave. */
export function speech(count: number, seed = 3): number[] {
  const random = seeded(seed);
  const bars: number[] = [];
  while (bars.length < count) {
    const word = 3 + Math.floor(random() * 6);
    const loud = 0.45 + random() * 0.55;
    for (let i = 0; i < word; i++) {
      bars.push(Math.max(0.12, loud * Math.sin(((i + 0.7) / (word + 0.4)) * Math.PI) * (0.7 + random() * 0.3)));
    }
    bars.push(0.08);
    if (random() > 0.7) bars.push(0.06);
  }
  return bars.slice(0, count);
}
