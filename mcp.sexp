(:VERSION 1 :SERVERS
	  ((:NAME "agent-lsp" :TRANSPORT
		  (:TYPE :STDIO
			 :COMMAND "bunx"
			 :ARGUMENTS
			 ("--bun"
			  "@blackwell-systems/agent-lsp"
			  "lisp:cl-lsp"
			  "go:gopls"
			  "rust:rust-analyzer"
			  "python:uvx,ty,server"
			  "javascript:bunx,--bun,typescript-language-server,--stdio"
			  "typescript:bunx,--bun,typescript-language-server,--stdio"))
		  :APPROVAL :ALLOW
		  :STARTUP-TIMEOUT-SECONDS 10
		  :TOOL-TIMEOUT-SECONDS 30)
	   (:NAME "bili" :TRANSPORT
		  (:TYPE :STDIO
			 :COMMAND "bunx"
			 :ARGUMENTS ("--bun" "billion-context" "mcp"))
		  :APPROVAL :ALLOW
		  :REQUIRED-P T
		  :STARTUP-TIMEOUT-SECONDS 10
		  :TOOL-TIMEOUT-SECONDS 60)
	   (:NAME "lightpanda" :TRANSPORT
		  (:TYPE :STDIO
			 :COMMAND "uvx"
			 :ARGUMENTS ("lightpanda" "mcp"))
		  :APPROVAL :READ-ONLY
		  :STARTUP-TIMEOUT-SECONDS 10
		  :TOOL-TIMEOUT-SECONDS 60)
	   (:NAME "jscpd" :TRANSPORT
		  (:TYPE :STDIO
			 :COMMAND "bunx"
			 :ARGUMENTS ("--bun" "jscpd@latest" "--mcp")
			 :DIRECTORY :WORKSPACE)
		  :APPROVAL :ALLOW
		  :STARTUP-TIMEOUT-SECONDS 10
		  :TOOL-TIMEOUT-SECONDS 60)))
