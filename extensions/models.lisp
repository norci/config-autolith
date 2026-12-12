(in-package #:autolith)

(register-openai-compatible-provider
 :name "tokenhub"
 :description "TokenHub"
 :endpoint "https://tokenhub.tencentmaas.com/v1/chat/completions"
 :api-key-environment-variable "TOKENHUB_API_KEY"
 :reasoning-parameter "reasoning_effort"
 :models '((:name "hy4"
            :description "Hunyuan hy4"
            :context-window 1048576
            :reasoning-efforts ("none" "minimal" "low" "medium" "high"))
           (:name "hy4-flash"
            :description "Hunyuan hy4 flash"
            :context-window 1048576
            :reasoning-efforts ("none" "minimal" "low" "medium" "high"))))
(register-openai-compatible-provider
 :name "nvidia"
 :description "nvidia"
 :endpoint "https://integrate.api.nvidia.com/v1/chat/completions"
 :api-key-environment-variable "NVIDIA_API_KEY"
 :reasoning-parameter "reasoning_effort"
 :models '((:name "thinkingmachines/inkling-2-small"
            :description "thinkingmachines/Inkling 2 Small"
            :context-window 1048576
            :reasoning-efforts ("none" "minimal" "low" "medium" "high"))
	   (:name "thinkingmachines/inkling-2-mini"
            :description "thinkingmachines/Inkling 2 Mini"
            :context-window 1048576
            :reasoning-efforts ("none" "minimal" "low" "medium" "high"))
	   (:name "minimaxai/minimax-m3.1-flash"
            :description "MiniMax-M3.1-Flash"
            :context-window 1048576
            :reasoning-efforts ("none" "minimal" "low" "medium" "high"))))

(when (fboundp 'register-systemone-provider)
  (register-systemone-provider
   :name        "ollama-systemone"
   :description "Ollama SystemOne decision endpoint"
   :endpoint    "http://127.0.0.1:11434/v1/systemone"
   :models      '("tev1:0.8b")))
