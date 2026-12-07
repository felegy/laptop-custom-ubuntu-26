HISTFILE=~/.zsh_history
HISTSIZE=10000
SAVEHIST=10000
setopt share_history hist_ignore_dups

autoload -Uz compinit && compinit
PROMPT='%n@%m:%~%# '

export GPG_TTY=$(tty)
command -v direnv >/dev/null && eval "$(direnv hook zsh)"
