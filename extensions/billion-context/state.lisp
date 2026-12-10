(in-package #:autolith/billion-context)

;;;; -- Configuration and state --

(defparameter *origin* "http://127.0.0.1:8787"
  "The billion-context proxy origin serving this conversation.")

(defparameter *plugin* "autolith"
  "The x-bili-plugin identity Autolith announces to the proxy.")

(defparameter *tool-timeout* 600
  "Deadline for one proxied tool call; compress may summarize for minutes.")

(defparameter *route-p* t
  "Whether activation points the configured provider at the proxy.

Routing is what lets the proxy see the conversation at all; without it the
proxy has no session and compress cannot fold anything.")

(defparameter *retry* 60
  "How long traffic stays direct after the proxy fails mid-turn.")

(defparameter *endpoints*
  '((:codex      . "AUTOLITH_PROVIDER_ENDPOINT")
    (:grok       . "AUTOLITH_GROK_PROVIDER_ENDPOINT")
    (:nous       . "AUTOLITH_NOUS_PROVIDER_ENDPOINT")
    (:fireworks  . "AUTOLITH_FIREWORKS_PROVIDER_ENDPOINT")
    (:opencode   . "AUTOLITH_OPENCODE_PROVIDER_ENDPOINT")
    (:openrouter . "AUTOLITH_OPENROUTER_PROVIDER_ENDPOINT")
    (:mistral    . "AUTOLITH_MISTRAL_PROVIDER_ENDPOINT"))
  "Provider families whose endpoint an environment variable can route.")

(defvar *active-p* nil
  "Whether a reachable proxy made this plugin register tools and route traffic.")

(defvar *suspended-until* nil
  "Universal time before which traffic stays direct after a proxy failure.")

(defvar *fallback-p* nil
  "Whether the current request already retried without the proxy.")

(defvar *conversation* nil
  "The conversation whose provider request is being prepared, or NIL.

Bound only for the dynamic extent of one provider request so that header
construction outside a request, such as provider reconfiguration, stays clean.")

(defvar *start-p* t
  "Whether activation starts a proxy when none answers at the configured origin.

Without this every start would need `bili start` run by hand before Autolith
can offer bili.compress or route traffic.")

(defvar *start-timeout* 15
  "How long activation waits for a freshly started proxy to answer.")

(defvar *status-cache* (make-hash-table :test #'equal)
  "The last proxy status reading per conversation identifier.")

(defparameter *cache-seconds* 5
  "How long one status reading answers later questions in the same turn.")

(defparameter *trigger-share* 0.75
  "Share of the window at which the compression prompt reaches the agent.

The proxy reports the folded request's occupancy, so the trigger is a fraction
of the window rather than a token count that suits one model only.")

(defparameter *reserve-share* 0.95
  "Wire occupancy above which the proxy's folding no longer stands in for compaction.

Below this share the proxy keeps every request inside the window, so a durable
summary would replace history the wire never carried.")

(defvar *post-wrapper* nil
  "The exact wrapper this plugin installed on PROVIDER-POST-EVENT-STREAM.")

(defvar *compact-wrapper* nil
  "The exact wrapper this plugin installed on AGENT-COMPACT-CONVERSATION.")

