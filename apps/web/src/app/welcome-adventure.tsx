import { useRef, useState } from "react";
import { IconCheck, IconGift, IconUsers, IconRewards, IconTasks } from "@/components/icons";
import { FREE_LIMITS, PREMIUM_PRICE } from "@/lib/entitlements";
import "./welcome.css";

const missions = ["Make my bed", "Water the plants", "Put toys away"];
const stages = ["Pick a mission", "Your mission", "Parent Center", "Reward shop", "Movie night!"];
const faces = ["happy", "determined", "thinking", "laughing", "wink"];

function Valley({ stage }: { stage: number }) {
  return (
    <div className="wa-valley" aria-hidden="true">
      <svg viewBox="0 0 440 158" preserveAspectRatio="none">
        <circle cx="352" cy="43" r="27" fill="var(--color-reward)" opacity=".82" />
        <path
          d="M18 44q3-12 17-10q12-25 33 0q14-4 19 10Z M255 26q6-10 14-7q10-17 23 0q10-3 13 7Z"
          fill="var(--color-surface-card)"
        />
        <path d="M0 90L115 18L208 107L293 49L378 94L440 56V158H0Z" fill="var(--color-primary-muted)" />
        <path
          d="M78 41L115 18L148 50L124 43L115 53L104 38Z M273 63L293 49L313 60L299 60L292 68L286 60Z"
          fill="var(--color-surface-card)"
        />
        <path d="M0 69Q92 92 174 114T440 66V158H0Z" fill="var(--color-primary)" />
        <path d="M0 107Q130 151 254 116T440 111V158H0Z" fill="var(--color-success)" />
        <g fill="var(--color-primary-deep)">
          {[19, 51, 80, 360, 397, 424].map((x, i) => (
            <path
              key={x}
              transform={`translate(${x} ${115 + (i % 3) * 7}) scale(${0.7 + (i % 3) * 0.22})`}
              d="M0 -48L-13 -24H-7L-18 -6H-3V4H3V-6H18L7 -24H13Z"
            />
          ))}
        </g>
        <path
          d="M102 158Q92 136 137 134T160 116Q207 132 157 140T145 158Z"
          fill="var(--color-reward-light)"
        />
        <path d="M302 109V60" stroke="var(--color-text)" strokeWidth="3" />
        <path d="M303 59L340 68L303 78Z" fill="var(--color-reward)" />
      </svg>
      <img key={stage} src={`/arz/head_${faces[stage]}.png`} alt="" width="120" height="120" />
    </div>
  );
}

function Demo() {
  const [stage, setStage] = useState(0);
  const [choice, setChoice] = useState("");
  const heading = useRef<HTMLHeadingElement>(null);
  function move(next: number) {
    setStage(next);
    requestAnimationFrame(() => heading.current?.focus({ preventScroll: true }));
  }
  return (
    <section id="try" className="wa-demo" aria-label="Interactive mission demo">
      <Valley stage={stage} />
      <div className="wa-body">
        <div className="flex items-center justify-between gap-2">
          <span className="wa-label">Try a mission</span>
          <strong className="wa-stars" key={stage === 3 ? "won" : "balance"} aria-live="polite">
            ★ {stage === 3 ? 10 : 0} stars
          </strong>
        </div>
        <h2 ref={heading} tabIndex={-1}>
          {stages[stage]}
        </h2>
        <p>
          {
            [
              "I’m Arz. Let’s earn a movie night!",
              "Pretend you’ve finished your chore.",
              "Now play the parent. Check the mission and approve it.",
              "You earned 10 stars. Movie night costs 10 stars.",
              "You spent 10 demo stars. Pick a film together!",
            ][stage]
          }
        </p>
        {stage === 0 ? (
          <div className="wa-options">
            {missions.map((m, i) => (
              <button
                key={m}
                onClick={() => {
                  setChoice(m);
                  move(1);
                }}
              >
                <span>{i + 1}</span>
                {m}
                <span aria-hidden>›</span>
              </button>
            ))}
          </div>
        ) : (
          <div className="wa-action">
            {stage < 3 ? (
              <strong>
                <IconTasks />
                {choice} · ★ 10
              </strong>
            ) : (
              <strong>
                <IconGift />
                Movie night · {stage === 3 ? "★ 10" : "Unlocked!"}
              </strong>
            )}
            <button className="btn-primary" onClick={() => move((stage + 1) % 5)}>
              <IconCheck />
              {["", "I did it!", "Approve · +10 stars", "Unlock movie night", "Play again"][stage]}
            </button>
          </div>
        )}
        <div className="wa-note">
          Demo only · No account needed
          {stage > 0 && stage < 4 && <button onClick={() => move(0)}>Restart</button>}
        </div>
      </div>
    </section>
  );
}

export function WelcomeAdventure({
  open,
}: {
  open: (mode: "signin" | "signup" | "join" | "kids") => void;
}) {
  return (
    <div className="wa-hero">
      <section>
        <h1>
          Small missions.
          <br />
          <span>
            Big little
            <br className="wa-break" /> achievements.
          </span>
        </h1>
        <p>
          Turn chores into missions. Kids collect stars, parents cheer them on, and everyone chooses
          rewards together.
        </p>
        <div className="wa-entries">
          <button onClick={() => open("signin")}>
            <IconUsers size={24} />
            <span>
              <b>Parent Center</b>
              <small>Sign in to manage missions</small>
            </span>
            <span aria-hidden>›</span>
          </button>
          <button onClick={() => open("kids")}>
            <IconRewards size={24} />
            <span>
              <b>Kids Station</b>
              <small>Open with your family PIN</small>
            </span>
            <span aria-hidden>›</span>
          </button>
        </div>
        <div className="wa-links">
          <button onClick={() => open("signup")}>Create a free family</button>
          <button onClick={() => open("join")}>Join with code</button>
        </div>
      </section>
      <Demo />
    </div>
  );
}

export function WelcomePlans() {
  return (
    <div className="wa-plans">
      <section>
        <h3>Free</h3>
        <strong>₱0 forever</strong>
        <p>
          {FREE_LIMITS.maxChildren} child · Up to {FREE_LIMITS.maxTasks} chores
        </p>
        <p>{FREE_LIMITS.historyDays} days of history</p>
        <p>Kids Station, stars and rewards</p>
      </section>
      <section>
        <h3>Premium</h3>
        <strong>{PREMIUM_PRICE.display}</strong>
        <p>Unlimited kids and chores</p>
        <p>Full history and co-parent access</p>
        <p>Allowance modes and weekly bonuses</p>
      </section>
    </div>
  );
}
