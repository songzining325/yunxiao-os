# YunxiaoOS — 全局 shell 默认值

# 编辑器
export EDITOR=nano
export VISUAL=nano

# 历史记录
export HISTSIZE=10000
export HISTFILESIZE=20000
export HISTCONTROL=ignoreboth:erasedups
shopt -s histappend 2>/dev/null || true

# 别名
alias ll='ls -alF --color=auto'
alias la='ls -A --color=auto'
alias l='ls -CF --color=auto'
alias grep='grep --color=auto'
alias egrep='egrep --color=auto'
alias fgrep='fgrep --color=auto'
alias df='df -h'
alias free='free -h'
alias yi='yunxiao-info'

# 彩色 man
export MANPAGER="${MANPAGER:-less -R}"
export LESS="-R -F -X"

# Python：禁止生成 __pycache__ 污染局部目录（量化脚本常用）
export PYTHONDONTWRITEBYTECODE=1
