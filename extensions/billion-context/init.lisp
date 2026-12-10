(in-package #:autolith)

(defpackage #:autolith/billion-context
  (:use #:cl)
  (:import-from #:autolith
                #:-> #:option #:non-empty-string
                #:*active-application* #:*configuration*
                #:*provider-context-request*
                #:agent #:agent-compact-conversation #:agent-conversation
                #:agent-provider #:agent-should-compact-p #:agent-tool-registry
                #:application #:application-conversation #:application-provider
                #:application-tool-registry #:augment-default-tool-registry
                #:config #:configuration #:configuration--provider-endpoint-for
                #:conversation #:conversation--persisted-model-selection-p
                #:conversation--project-record #:conversation-context-usage-sample
                #:conversation-identifier #:conversation-input-items-for-family
                #:json-decode #:json-encode #:json-get #:json-object
                #:make-context-contribution #:model-provider
                #:openai-compatible-provider #:openai-compatible-provider-headers
                #:platform-setenv #:provider-cache-prefix--entry
                #:provider-configuration #:provider-context--header-components
                #:provider-context--sample-matches-p #:provider-context--soft-header
                #:provider
                #:provider-family #:provider-model-family
                #:provider-open-response-stream
                #:provider-request-input-token-estimate
                #:register-context-contributor #:request-context
                #:request-context-compaction-p #:request-context-conversation
                #:tool #:tool-context #:tool-context-conversation
                #:tool-execute #:tool-execution-policy #:tool-failure
                #:tool-registry #:tool-registry-describe-namespace
                #:tool-registry-provider-schemas #:tool-registry-register
                #:tool-success)
  (:export #:bili-register-tools #:bili-status))

(in-package #:autolith/billion-context)

(dolist (name '("state" "io" "domain" "integration"))
  (load (merge-pathnames (format nil "~A.lisp" name)
                         (uiop:pathname-directory-pathname *load-truename*))))
