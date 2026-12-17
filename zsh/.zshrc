# Time startup speed
# zmodload zsh/zprof

# Source Zap Plugin Manager
[ -f "$HOME/.local/share/zap/zap.zsh" ] && source "$HOME/.local/share/zap/zap.zsh"

###########
# Options #
###########

# remove / so that ctrl+w deletes only to /
# original: WORDCHARS='*?_-.[]~=/&;!#$%^(){}<>'
WORDCHARS='*?_-.[]~=&;!#$%^(){}<>'
export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
export XDG_CACHE_HOME="${XDG_CACHE_HOME:-$HOME/.cache}"
export XDG_DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
export XDG_STATE_HOME="${XDG_STATE_HOME:-$HOME/.local/state}"

HISTFILE="${XDG_STATE_HOME}/zsh/history"
export LESSHISTFILE=-
export PYTHON_HISTORY="${XDG_STATE_HOME}/python/history"
export CUDA_CACHE_PATH="${XDG_CACHE_HOME}/nv"
export CUPY_CACHE_DIR="${XDG_CACHE_HOME}/cupy"
export TRITON_CACHE_DIR="${XDG_CACHE_HOME}/triton"
export NPM_CONFIG_USERCONFIG="${XDG_CONFIG_HOME}/npm/npmrc"
export NPM_CONFIG_CACHE="${XDG_CACHE_HOME}/npm"
export NODE_REPL_HISTORY="${XDG_STATE_HOME}/node_repl_history"
export IPYTHONDIR="${XDG_CONFIG_HOME}/ipython"
export MATPLOTLIBRC="${XDG_CONFIG_HOME}/matplotlib"
export JUPYTER_CONFIG_DIR="${XDG_CONFIG_HOME}/jupyter"
export SQLITE_HISTORY="${XDG_STATE_HOME}/sqlite_history"
export PSQL_HISTORY="${XDG_STATE_HOME}/psql_history"
export GOPATH="${XDG_DATA_HOME}/go"
export GOMODCACHE="${XDG_CACHE_HOME}/go/mod"
export GRADLE_USER_HOME="${XDG_DATA_HOME}/gradle"
export TEXMFVAR="${XDG_CACHE_HOME}/texlive/texmf-var"
export TEXMFCONFIG="${XDG_CONFIG_HOME}/texlive/texmf-config"
export TEXMFHOME="${XDG_DATA_HOME}/texmf"
export BUNDLE_USER_CONFIG="${XDG_CONFIG_HOME}/bundle"
export BUNDLE_USER_CACHE="${XDG_CACHE_HOME}/bundle"
export BUNDLE_USER_PLUGIN="${XDG_DATA_HOME}/bundle"
# Activate on new NVMe (kept at ~/.cargo and ~/.rustup on arrakis to avoid disrupting active Rust builds):
# export CARGO_HOME="${XDG_DATA_HOME}/cargo"
# export RUSTUP_HOME="${XDG_DATA_HOME}/rustup"
HISTSIZE=10000
SAVEHIST=10000
# Using case insensitive completion
CASE_SENSITIVE="false"
# Autocorrect commands
ENABLE_CORRECTION="true"
COMPLETION_WAITING_DOTS="false"

export EDITOR="/usr/bin/nvim"
export MANPAGER='nvim +Man!'
export PATH="$HOME/bin:$PATH"
export PATH="$HOME/.local/bin:$PATH"
export PATH="$HOME/.cargo/bin:$PATH"
export PATH="${GOPATH}/bin:$PATH"
export MAMBA_ROOT_PREFIX="/home/ani/micromamba"
# export SSH_AUTH_SOCK="$XDG_RUNTIME_DIR/ssh-agent.socket"
# Kitty's ssh kitten copies shell config to the remote, so the above line
# clobbers the forwarded agent socket. Only set it locally; on remote hosts,
# recover the forwarded socket from /tmp/ssh-* if it was overwritten.
if [[ -n "$SSH_CONNECTION" ]]; then
    if [[ -z "$SSH_AUTH_SOCK" || ! -S "$SSH_AUTH_SOCK" ]]; then
        _sock="$(command find /tmp/ssh-* -name 'agent.*' -uid "$(id -u)" 2>/dev/null | head -1)"
        [[ -n "$_sock" ]] && export SSH_AUTH_SOCK="$_sock"
        unset _sock
    fi
else
    export SSH_AUTH_SOCK="$XDG_RUNTIME_DIR/ssh-agent.socket"
fi

# For Ruby Gems
export GEM_HOME="$(gem env user_gemhome)"
export PATH="$PATH:$GEM_HOME/bin"

# QT theme
export QT_QPA_PLATFORMTHEME=qt5ct

# eza colors — reference the terminal's 16 ANSI colors so eza follows the theme
export EZA_COLORS="di=38;5;3:ex=38;5;1:ln=38;5;6:bd=38;5;5:cd=38;5;5:pi=38;5;4:so=38;5;4:da=38;5;8:ur=38;5;3:uw=38;5;1:ux=38;5;2:ue=38;5;2:gr=38;5;3:gw=38;5;1:gx=38;5;2:tr=38;5;3:tw=38;5;1:tx=38;5;2:uu=38;5;8:gu=38;5;8:sn=38;5;2:sb=38;5;2:nb=38;5;8:nk=38;5;7:nm=38;5;3:ng=38;5;3:nt=38;5;1"

# For TF to work properly
# export XLA_FLAGS=--xla_gpu_cuda_data_dir=/opt/cuda/nvvm/libdevice/libdevice.10.bc
export XLA_FLAGS=--xla_gpu_cuda_data_dir=/opt/cuda/

# Flags for Japanese input
# env = GTK_IM_MODULE,fcitx # don't need for wayland
# export GTK_IM_MODULE=wayland # may use
export QT_IM_MODULE=fcitx
export XMODIFIERS=@im=fcitx
# maybe be needed for kitty support
export GLFW_IM_MODULE=ibus


# Append to hist file rather than overwrite
setopt INC_APPEND_HISTORY
# Ignore duplicates when using up/down arrow
setopt HIST_FIND_NO_DUPS
# Don't add duplicates to hist file
setopt HIST_IGNORE_DUPS
# Don't record commands prefixed with a leading space
setopt HIST_IGNORE_SPACE
# Use #, ~, ^ as patterns. Raise error if no match
setopt extendedglob nomatch
# Allow tab completion on hidden files
setopt globdots
# Highlight matches when completing
zstyle ':completion:*' menu select


# Show hidden files when completing
_comp_options+=(globdots)

# Try searching history before using zsh's completion
ZSH_AUTOSUGGEST_STRATEGY=(history completion)

# disable right arrow and click from completion
# Based on this stack overflow answer of how to remove an element from an array https://stackoverflow.com/a/25172688/154703
ZSH_AUTOSUGGEST_ACCEPT_WIDGETS[$ZSH_AUTOSUGGEST_ACCEPT_WIDGETS[(i)vi-forward-char]]=()

# Secrets are not exported globally. They live in KeePassXC (Machine Secrets) and load per tree
# through direnv (an .envrc with `use secret NAME...`, kept outside this repo), or per command
# with `sec NAME... -- cmd`.

# Aliases
[ -f ~/.aliases ] && source ~/.aliases

####################
# Custom Functions #
####################

# FZF
function fzf_config {
    # If slow performance, remove --ansi, --color always, and whole exa command
    FZF_PREVIEW="bat --color always {} || exa --all --sort=type --tree --level 3 --color-scale {}"
    FZF_FIND="fd --hidden --strip-cwd-prefix --exclude micromamba --exclude .git --color always"
    export FZF_DEFAULT_COMMAND="$FZF_FIND"
    export FZF_DEFAULT_OPTS="--ansi --color=16,bg+:-1,fg+:11,hl:3,hl+:9,pointer:9,prompt:3,spinner:3,info:8,border:8"

    export FZF_CTRL_T_COMMAND="$FZF_FIND"
    export FZF_CTRL_T_OPTS="--preview '($FZF_PREVIEW) 2> /dev/null' --bind 'ctrl-/:change-preview-window(down|hidden|)'"

    export FZF_CTRL_R_OPTS="
    --preview 'echo {}' --preview-window up:3:hidden:wrap
    --bind 'ctrl-/:toggle-preview'
    --color header:italic
    --header 'Press CTRL-/ to show full command.'"

    export FZF_ALT_C_COMMAND="$FZF_FIND --type d"
    export FZF_ALT_C_OPTS="--preview 'tree -C {}'"
}

function y() {
    local tmp="$(mktemp -t "yazi-cwd.XXXXXX")" cwd
    command yazi "$@" --cwd-file="$tmp"
    IFS= read -r -d '' cwd < "$tmp"
    [ "$cwd" != "$PWD" ] && [ -d "$cwd" ] && builtin cd -- "$cwd"
    rm -f -- "$tmp"
}

function fzf_open_file {
    local file
    { file="$(fzf)" && [ -f "$file" ] && xdg-open "$file" &> /dev/null &; disown} </dev/tty
}


##################
# Plugin Configs #
##################

# zsh-vi-mode config. Not using zvm_opts because it is not working
# Must be manually set before sourcing zsh-vi-mode
function zvm_before_init_opts() {
    # Use the better key engine
    ZVM_READKEY_ENGINE=$ZVM_READKEY_ENGINE_NEX
    # Use insert mode by default
    ZVM_LINE_INIT_MODE=$ZVM_MODE_INSERT
    # jk to switch to command mode
    ZVM_VI_ESCAPE_BINDKEY=jk
    # Switching between Insert and Normal mode have less timeout but not too low so that jk works
    ZVM_KEYTIMEOUT=0.1
    # Enable system clipboard support
    ZVM_SYSTEM_CLIPBOARD_ENABLED=true

    # Change highlight colors
    ZVM_VI_HIGHLIGHT_BACKGROUND=#3e4452
    ZVM_VI_HIGHLIGHT_FOREGROUND=#abb3be
}

# Fix compatibility issues with zsh-vi-mode
function zvm_after_init() {
    # Use FZF's completion and keybinds
    [ -f /usr/share/fzf/key-bindings.zsh ] && source /usr/share/fzf/key-bindings.zsh
    [ -f /usr/share/fzf/completion.zsh ] && source /usr/share/fzf/completion.zsh
    fzf_config

    # Cycle backwards through completion suggestions
    bindkey '^[[Z' reverse-menu-complete

    # Ctrl+space to accept suggestion, ctrl+enter to acecpt, execute
    bindkey '^ ' autosuggest-accept
    # TODO: execute doesn't work, using kitty workaround for now
    # bindkey '^\n' autosuggest-execute

    # Ctrl+o to open file using fzf
    zvm_define_widget fzf_open_file
    bindkey '^o' fzf_open_file
}


#############################
# Autogenerated Code Blocks #
#############################

# >>> mamba initialize >>>
# !! Contents within this block are managed by 'mamba init' !!
export MAMBA_EXE='/usr/bin/micromamba';
export MAMBA_ROOT_PREFIX='/home/ani/micromamba';
__mamba_setup="$("$MAMBA_EXE" shell hook --shell zsh --root-prefix "$MAMBA_ROOT_PREFIX" 2> /dev/null)"
if [ $? -eq 0 ]; then
    eval "$__mamba_setup"
else
    alias micromamba="$MAMBA_EXE"  # Fallback on help from mamba activate
fi
unset __mamba_setup
# <<< mamba initialize <<<

# direnv
eval "$(direnv hook zsh)"

###########
# Plugins #
###########
plug "zsh-users/zsh-autosuggestions"
zvm_before_init_opts ; plug "jeffreytse/zsh-vi-mode"
plug "zsh-users/zsh-syntax-highlighting"

###################
# Starship prompt #
###################

eval "$(starship init zsh)"


#############
# SSH Agent #
#############

# TODO: do I need this? or is systemd sufficent

# if ! pgrep -u "$USER" ssh-agent > /dev/null; then
#     ssh-agent -t 1h > "$XDG_RUNTIME_DIR/ssh-agent.env"
# fi
#
# if [[ ! -f "$SSH_AUTH_SOCK" ]]; then
#     source "$XDG_RUNTIME_DIR/ssh-agent.env" >/dev/null
# fi

# Completes measurement of zsh startup speed
# zprof

mkdir -p "${XDG_CACHE_HOME:-$HOME/.cache}/zsh"
fpath+=~/.zfunc; autoload -Uz compinit; compinit -d "${XDG_CACHE_HOME:-$HOME/.cache}/zsh/zcompdump-$ZSH_VERSION"
