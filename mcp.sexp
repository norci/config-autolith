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
			  "python:bunx,--bun,-p,pyright,pyright-langserver,--stdio"
			  "javascript:bunx,--bun,typescript-language-server,--stdio"
			  "typescript:bunx,--bun,typescript-language-server,--stdio")
			 :DIRECTORY :WORKSPACE))
	   (:NAME "hy-repl" :TRANSPORT
		  (:TYPE :STDIO
			 :COMMAND "uvx"
			 :ARGUMENTS
			 ("--from" "/home/josephx/code/hy-repl-mcp" "hy-repl-mcp")
			 :DIRECTORY :WORKSPACE)
		  :APPROVAL :PROMPT
		  :STARTUP-TIMEOUT-SECONDS 30
		  :TOOL-TIMEOUT-SECONDS 300)
	   (:NAME "lightpanda" :TRANSPORT
		  (:TYPE :STDIO
			 :COMMAND "uvx"
			 :ARGUMENTS ("lightpanda" "mcp")
			 :DIRECTORY :WORKSPACE)
		  :APPROVAL :READ-ONLY
		  :STARTUP-TIMEOUT-SECONDS 60
		  :TOOL-TIMEOUT-SECONDS 300)
	   (:NAME "jscpd" :TRANSPORT
		  (:TYPE :STDIO
			 :COMMAND "bunx"
			 :ARGUMENTS ("--bun" "jscpd@latest" "--mcp")
			 :DIRECTORY :WORKSPACE)
		  :APPROVAL :ALLOW
		  :STARTUP-TIMEOUT-SECONDS 60
		  :TOOL-TIMEOUT-SECONDS 300)))
