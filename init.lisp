(in-package #:autolith)

;;;; -- User plugins --

(mapc (lambda (name)
        (load (merge-pathnames (format nil "autolith/extensions/~A.lisp" name)
                               (uiop:xdg-config-home))))
      '(
	"tool-registry-augment"
	"models"
	"resource-read-required-parameters"
	"openrouter-routing"
        "always-selected-skills"
        "billion-context/init"
        "lisp-ast-tools"
        ;; "personal-instructions"
        ;; "reminder"
        "web-search"
	"workflow/init"
	))

(setf *conversation-title-generation-output-tokens* 4096
      *task-default-reasoning-effort* "high"
      *permissions-model-token-budget* 32768)

(setf dexador.util:*default-proxy* nil)

(setf cl-llm-provider-api:*rlm-output-reserve-tokens* 64000
      cl-llm-provider-api:*rlm-output-reserve-share* 1)
