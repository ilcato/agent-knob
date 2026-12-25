/**
 * The messages from the bridge to the knob, as the tests read them. The protocol is described in
 * docs/protocol.md; the bridge's own types are in core/Sources/AgentKnobCore/KnobProtocol.swift.
 */

export const PROTOCOL_VERSION = 2;

/** Approval outcomes. */
export type Decision = "accept" | "acceptForSession" | "acceptAlways" | "decline" | "cancel";

/** Summary status of a thread, for the Dial. */
export type ThreadStatus = "idle" | "running" | "waiting" | "done" | "error";

/** Where the data comes from and whether it is up to date. */
export type SourceStatus =
  /** The state is current. */
  | "online"
  /** A program isn't responding: the state is the last one received. */
  | "offline"
  /** No program is connected, or one must be connected again. */
  | "unpaired"
  /** Fake data of the demo mode. */
  | "demo";

export interface ThreadSummary {
  id: string;
  project: string;
  title: string;
  /** Agent that runs it, e.g. "claude", "codex". */
  provider: string;
  /** The program it comes from, if more than one is visible. */
  origin?: string;
  status: ThreadStatus;
  /** true if it has finished and you haven't looked at it yet. */
  unread?: boolean;
  /** Since when it has been in this status (ISO date), if known. */
  since?: string;
  /** With `error`: the error message. */
  statusDetail?: string;
  /** With `done`: the agent's last message and the duration of the last turn. */
  lastMessage?: string;
  durationMs?: number;
  /** Only if it is working and the bridge can stop it: identifies that run, and changes with the next one. */
  stopId?: string;
}

export interface ApprovalOption {
  /** Missing for the standard options: the knob uses its own text for `decision`. */
  label?: string;
  decision: Decision;
  /** The program's warning: the knob asks for a stronger confirmation (long press). */
  warning?: string;
}

export interface QuestionOption {
  label: string;
  description?: string;
}

export interface Question {
  id: string;
  header: string;
  question: string;
  options: QuestionOption[];
  multiSelect?: boolean;
  /** With `multiSelect`: how many options must be chosen at least; if missing, one. */
  minSelections?: number;
  /** true if it can also be answered with free text (only from the computer). */
  allowCustomAnswer?: boolean;
}

interface WaitingBase {
  requestId: string;
  /** Always a thread that is in `threads`. */
  threadId: string;
  /** Since when it has been waiting (ISO date), if known. */
  createdAt?: string;
  /** true if it can't be answered from the knob: show it, but the answer is given on the computer. */
  readOnly?: boolean;
  /**
   * Changes every time what the request shows changes, and comes back with the answer: this way
   * nobody approves a text other than the one they read. If it is missing, it can't be answered.
   */
  revision?: string;
  /** true if a text has been truncated to the protocol limits. */
  truncated?: boolean;
}

/** A request waiting for you. */
export type WaitingItem =
  | (WaitingBase & {
      type: "approval";
      /**
       * Type of request: command, file-change, file-read, permission, mcp-elicitation; unknown if the
       * program doesn't say what the agent is asking.
       */
      kind: string;
      /** Main line: the command, the file or the request in short. Empty if the agent doesn't say. */
      summary: string;
      /** The text to approve, in full. */
      detail?: string;
      /** Why the agent is asking, if it says. */
      reason?: string;
      options: ApprovalOption[];
    })
  | (WaitingBase & {
      type: "question";
      /** Empty if it can be read only on the computer. */
      questions: Question[];
    });

export type AlertKind = "approval" | "question" | "done" | "error";

export interface StateMessage {
  type: "state";
  source: SourceStatus;
  /** With `offline` and `unpaired`: the program that isn't responding, or that must be connected. */
  sourceName?: string;
  threads: ThreadSummary[];
  waiting: WaitingItem[];
}

export interface AlertMessage {
  type: "alert";
  kind: AlertKind;
  threadId: string;
  requestId?: string;
}

/** Why an answer wasn't forwarded. */
export type ResultCode =
  /** The request has already been resolved elsewhere. */
  | "resolved"
  /** The request is no longer the one the knob showed: `revision` is different. */
  | "changed"
  /** The bridge can't answer this request. */
  | "read_only"
  /** The agent's program can't be reached. */
  | "offline"
  | "error";

/** The outcome of an answer or of a stop. The bridge sends it only when certain, and before the state that follows. */
export interface ResultMessage {
  type: "result";
  /** Missing in the outcome of a stop. */
  requestId?: string;
  /** That of the answer it refers to. */
  responseId?: number;
  ok: boolean;
  code?: ResultCode;
  /** With `offline`: the program that can't be reached, written as in `ThreadSummary`. */
  origin?: string;
}

export interface BridgeHello {
  type: "hello";
  protocol: number;
  bridge: string;
  /** Computer time: Unix seconds, and the minutes to add to get the local time. */
  time: number;
  utcOffsetMin: number;
}

/** Messages from the bridge to the knob. */
export type BridgeMessage =
  /** Answer to the greeting. The bridge repeats it every hour to correct the clock. */
  | BridgeHello
  | StateMessage
  /** One-off event that makes the knob play a sound and vibrate. */
  | AlertMessage
  | ResultMessage;
