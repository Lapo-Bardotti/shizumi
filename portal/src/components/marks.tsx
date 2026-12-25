import { statusLabel } from "@/lib/format";

type Status = keyof typeof statusLabel;

// Each state has its own shape, so it reads without colour: ring, half disc, eye, disc with a tick, hourglass bars.
const shapes: Record<Status, React.ReactNode> = {
  todo: <circle cx="6" cy="6" r="4.6" />,
  doing: <><circle cx="6" cy="6" r="4.6" /><path className="half" d="M6 1.4a4.6 4.6 0 0 1 0 9.2z" /></>,
  review: <><path d="M1 6c1.4-2.4 3-3.6 5-3.6S9.6 3.6 11 6c-1.4 2.4-3 3.6-5 3.6S2.4 8.4 1 6z" /><circle cx="6" cy="6" r="1.4" /></>,
  done: <><circle cx="6" cy="6" r="5.2" /><path d="M3.6 6.2l1.7 1.7 3.2-3.6" stroke="var(--bg)" /></>,
  waiting: <path d="M2.5 1.5h7M2.5 10.5h7M3.5 1.5c0 3 5 3 5 9M8.5 1.5c0 3-5 3-5 9" />,
};

export function StatusMark({ status, archived }: { status: Status; archived?: boolean }) {
  return (
    <span className={`status ${status}`}>
      <svg viewBox="0 0 12 12" aria-hidden="true">{shapes[status]}</svg>
      {statusLabel[status]}{archived ? " · Arquivado" : ""}
    </span>
  );
}
