import { useEffect, useState } from "react";
import type { Child, Reward, TaskCompletion } from "@/lib/types";
import { ChildAvatar } from "@/lib/ui";
import { arzPlay } from "@/components/arz-companion";

const paths = {
  Missions: "M4 21V4Q8 1 13 4T21 4V15Q17 17 13 15T4 15",
  Shop: "M3 9H21V21H3ZM2 6H22V10H2ZM12 6V21M12 6C2 6 7 -3 12 6C17 -3 22 6 12 6",
  Wishes: "M12 21L3 12C-2 5 7 0 12 7C17 0 26 5 21 12Z",
  Badges: "M12 2L15 8L22 9L17 14L18 21L12 18L6 21L7 14L2 9L9 8Z",
  Games:
    "M7 6H17Q20 6 21 12L22 18Q21 22 16 16H8Q3 22 2 18L3 12Q4 6 7 6M6 11H10M8 9V13M15 12H15.2M18 10H18.2",
  Summit: "M1 20L10 4L15 12L18 8L23 20ZM7 10L10 12L13 9",
  Sun: "M17 12A5 5 0 1 1 7 12A5 5 0 1 1 17 12M12 1V4M12 20V23M1 12H4M20 12H23M4 4L6 6M18 18L20 20M4 20L6 18M18 6L20 4",
  Leaf: "M3 21L15 9M6 18Q0 5 21 3Q19 24 6 18Z",
  Moon: "M19 17A10 10 0 0 1 8 3A10 10 0 1 0 19 17Z",
  Kite: "M12 2L21 8L12 18L3 8ZM3 8H21M12 2V18Q18 22 9 22",
  Boat: "M2 16H22L18 21H6ZM11 2V14H3ZM14 6L20 14H14Z",
};
const stickers = ["Sun", "Leaf", "Summit", "Moon", "Kite", "Boat"] as const;
const tabs = ["Missions", "Shop", "Wishes", "Badges", "Games"] as const;
export type Zone = (typeof tabs)[number];

function SymbolIcon({ name }: { name: keyof typeof paths }) {
  return (
    <svg
      aria-hidden="true"
      width="25"
      height="25"
      viewBox="0 0 24 24"
      stroke="currentColor"
      strokeWidth="2"
      strokeLinejoin="round"
      strokeLinecap="round"
      fill="none"
    >
      <path d={paths[name]} />
    </svg>
  );
}

export function Dock({ zone, go, games }: { zone: Zone; go: (z: Zone) => void; games: boolean }) {
  return (
    <nav className="ad-dock" aria-label="Kids Station">
      {tabs
        .filter((t) => games || t !== "Games")
        .map((t) => (
          <button key={t} aria-current={zone === t ? "page" : undefined} onClick={() => go(t)}>
            <SymbolIcon name={t} />
            {t}
          </button>
        ))}
    </nav>
  );
}

export function useLocalChoice(key: string) {
  const [saved, setSaved] = useState({ key: "", value: "" });
  useEffect(() => {
    try {
      setSaved({ key, value: localStorage.getItem(key) ?? "" });
    } catch {
      /* Private browser */
    }
  }, [key]);
  return [
    saved.key === key ? saved.value : "",
    (value: string) => {
      setSaved({ key, value });
      try {
        localStorage.setItem(key, value);
      } catch {
        /* Keep the in-memory selection */
      }
    },
  ] as const;
}

export function Goal({ goal, stars }: { goal: Reward; stars: number }) {
  const left = goal.pointCost - stars;
  return (
    <div className={left <= 0 ? "ad-goal goal-won" : "ad-goal"} role="status">
      <strong>{goal.name}</strong> ·{" "}
      {left > 0 ? `${left} more ${left === 1 ? "star" : "stars"}` : "Goal reached!"}
      <progress
        className="reward-meter"
        aria-label={`Stars toward ${goal.name}`}
        max={1}
        value={left <= 0 ? 1 : Math.max(0, stars) / Math.max(1, goal.pointCost)}
      />
    </div>
  );
}

export function Adventure({
  child,
  kids,
  records,
  goal,
  zone,
  go,
  switchPlayer,
}: {
  child: Child;
  kids: Child[];
  records: TaskCompletion[];
  goal?: Reward;
  zone: Zone;
  go: (z: Zone) => void;
  switchPlayer: () => void;
}) {
  const key = `kiddo.adventure.${child.familyId}.${child.id}`;
  const [theme, choose] = useLocalChoice(key + ".theme");
  const [album, save] = useLocalChoice(key + ".album");
  const [day, setDay] = useState(() => new Date().toDateString());
  const [edit, setEdit] = useState(false);
  useEffect(() => {
    if (goal && child.activePoints >= goal.pointCost) arzPlay("excited");
  }, [child.activePoints, goal?.id, goal?.pointCost]);
  useEffect(() => {
    const timer = setInterval(() => setDay(new Date().toDateString()), 15000);
    return () => clearInterval(timer);
  }, []);
  const approved = records.filter(
    (r) => r.status === "APPROVED" && r.completedAt && new Date(r.completedAt).toDateString() === day,
  );
  const done = approved.filter((r) => r.childId === child.id).length;
  const team = kids.filter((k) => approved.some((r) => r.childId === k.id)).length;
  const [opened, ...owned] = album.split("|");
  const themes = ["Ocean", "Sunset", "Forest"];
  const color =
    theme === "Sunset"
      ? "var(--color-reward)"
      : theme === "Forest"
        ? "var(--color-success)"
        : theme === "Ocean"
          ? "var(--color-primary)"
          : child.avatar.colorHex;
  const home = zone === "Missions";
  const badges = zone === "Badges";
  function openChest() {
    const found = stickers.filter((s) => !owned.includes(s));
    const pool = found.length ? found : stickers;
    const prize = pool[Math.floor(Math.random() * pool.length)];
    save([day, prize, ...owned.filter((s) => s !== prize)].join("|"));
    arzPlay("excited");
  }
  return (
    <>
      <div className="ad-hero" style={{ "--land": color } as React.CSSProperties}>
        <div className="flex flex-wrap items-center gap-3">
          <button
            className="ad-avatar"
            onClick={() => setEdit(!edit)}
            aria-expanded={edit}
            aria-label="Customize my avatar"
          >
            <ChildAvatar
              emoji={child.avatar.emoji}
              colorHex={color}
              photoURL={child.photoURL}
              photoData={child.photoData}
              size={52}
              name={child.name}
            />
            <span aria-hidden>✎</span>
          </button>
          <div className="min-w-0 flex-1">
            <h1 tabIndex={-1} className="text-xl font-bold">
              {home ? `Hi, ${child.name}!` : zone}
            </h1>
            <strong className="ad-pop inline-block" key={child.activePoints} aria-live="polite">
              ★ {child.activePoints} stars
            </strong>
          </div>
          <button className="trail-link" onClick={switchPlayer}>
            Switch player
          </button>
        </div>
        {edit && (
          <div className="mt-3 flex flex-wrap gap-2">
            {["Original", ...themes].map((t) => (
              <button
                key={t}
                className="trail-link"
                aria-pressed={(theme || "Original") === t}
                onClick={() => choose(t)}
              >
                {t}
              </button>
            ))}
          </div>
        )}
        {home && (
          <>
            <div className="ad-map" aria-label={`${done} approved missions today`}>
              <svg viewBox="0 0 340 86" preserveAspectRatio="none" aria-hidden="true">
                <path
                  fill="var(--land)"
                  opacity=".25"
                  d="M0 60L65 10L122 55L196 4L255 60L320 12L340 38V86H0Z"
                />
                <path d="M0 65Q85 22 170 54T340 38V86H0Z" fill="var(--land)" opacity=".35" />
                <path
                  d="M33 56Q100 4 170 45T307 30"
                  stroke="currentColor"
                  strokeWidth="3"
                  strokeDasharray="4 7"
                  fill="none"
                />
              </svg>
              {[1, 2, 3].map((n) => (
                <span key={n} data-done={done >= n}>
                  {done >= n ? "✓" : n}
                </span>
              ))}
            </div>
            <button className="trail-link" onClick={() => go("Badges")}>
              {done} approved today ·{" "}
              {opened === day ? "My stickers" : done ? "Open chest" : "1 to unlock chest"}
            </button>
            {goal && <Goal goal={goal} stars={child.activePoints} />}
          </>
        )}
      </div>
      {badges && (
        <section className="card mt-4 space-y-4">
          <h2 className="text-xl font-bold">Daily treasure</h2>
          {opened === day ? (
            <p role="status" className="ad-pop">
              You found the {owned[0]} sticker! Come back tomorrow.
            </p>
          ) : done ? (
            <button className="btn-primary" onClick={openChest}>
              <SymbolIcon name="Shop" /> Open chest
            </button>
          ) : (
            <p>Finish one mission today and get it approved to unlock a sticker.</p>
          )}
          <h3 className="font-bold">
            My sticker book · {owned.length}/{stickers.length}
          </h3>
          <div className="ad-grid">
            {stickers.map((s) => (
              <div key={s} data-found={owned.includes(s)}>
                <SymbolIcon name={s} />
                {owned.includes(s) ? s : "Locked"}
              </div>
            ))}
          </div>
          <h3 className="font-bold">
            Family climb · {team}/{kids.length}
          </h3>
          <progress className="reward-meter" max={kids.length} value={team} aria-label="Family climb" />
          <p>
            {team === kids.length
              ? "Everyone made it to the summit!"
              : "Each explorer needs one approved mission today. You can do it together!"}
          </p>
        </section>
      )}
    </>
  );
}

function shuffled() {
  const deck = [...stickers, ...stickers];
  for (let n = deck.length - 1; n > 0; n--) {
    const j = Math.floor(Math.random() * (n + 1));
    [deck[n], deck[j]] = [deck[j], deck[n]];
  }
  return deck;
}

export function TrailPairs() {
  const [deck, deal] = useState(shuffled);
  const [open, flip] = useState<number[]>([]);
  const [matched, keep] = useState<number[]>([]);
  useEffect(() => {
    if (open.length !== 2) return;
    const timer = setTimeout(() => flip([]), 900);
    return () => clearTimeout(timer);
  }, [open]);
  return (
    <section className="card mt-4 space-y-4">
      <h2 className="text-xl font-bold">Trail pairs</h2>
      <p role="status">
        {matched.length === deck.length
          ? "You found all six pairs!"
          : `Turn over two cards to find a match. ${matched.length / 2} of 6 pairs.`}
      </p>
      <div className="ad-grid">
        {deck.map((s, i) => {
          const visible = matched.includes(i) || open.includes(i);
          return (
            <button
              key={i}
              disabled={visible}
              aria-label={`Card ${i + 1}: ${visible ? s : "hidden"}`}
              onClick={() => {
                if (open.length === 2) return;
                if (open.length && deck[open[0]] === s) {
                  keep([...matched, ...open, i]);
                  flip([]);
                  arzPlay("happy");
                } else flip([...open, i]);
              }}
            >
              {visible ? <SymbolIcon name={s} /> : "?"}
            </button>
          );
        })}
      </div>
      <button
        className="trail-link"
        onClick={() => {
          deal(shuffled());
          keep([]);
          flip([]);
        }}
      >
        Shuffle and restart
      </button>
    </section>
  );
}
