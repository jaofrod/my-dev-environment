# usando terraform de forma "hack" só para orquestrar scripts locais.
# assumindo sistema debian-based.

# Como usar:
# 1) Instale o Terraform (https://developer.hashicorp.com/terraform/downloads)
# 2) Salve este arquivo como main.tf na pasta 'environment/terraform/'
# 3) Crie os arquivos de configuração que serão linkados (ex: environment/.zshrc)
# 4) Rode: terraform init -upgrade
# 5) Rode: terraform plan
# 6) Rode: terraform apply

terraform {
  required_version = ">= 1.0.0"

  required_providers {
    null = {
      source  = "hashicorp/null"
      version = "~> 3.2"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.4"
    }
  }
}

provider "null" {}
provider "local" {}

# pega o diretório home
data "external" "home_dir" {
  program = ["sh", "-c", "echo '{\"home\":\"'$(echo ~)'\"}'"]
}

resource "local_file" "zshrc_final" {
  content  = templatefile("${path.module}/../.zshrc", {})
  filename = "${path.temp}/.zshrc.tf"
}

resource "null_resource" "bootstrap" {
  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    command = <<-EOT
      set -euo pipefail

      echo "[bootstrap] Atualizando lista de pacotes..."
      sudo apt-get update -y

      echo "[bootstrap] Instalando pacotes base..."
      sudo DEBIAN_FRONTEND=noninteractive apt-get install -y \
        git \
        curl \
        build-essential
    EOT
  }
}

resource "null_resource" "shell_tools" {
  depends_on = [
    null_resource.bootstrap,
    local_file.zshrc_final
  ]

  triggers = {
    zshrc_content = local_file.zshrc_final.content
  }

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    command = <<-EOT
      set -euo pipefail

      echo "[shell_tools] Instalando zsh, fzf, ripgrep, tmux, kitty..."
      sudo DEBIAN_FRONTEND=noninteractive apt-get install -y \
        zsh \
        fzf \
        ripgrep \
        tmux \
        kitty

      echo "[shell_tools] Criando symlink para .zshrc gerado pelo Terraform..."
      ln -sf "${local_file.zshrc_final.filename}" "${data.external.home_dir.result.home}/.zshrc"
    EOT
  }
}

resource "null_resource" "install_asdf" {
  depends_on = [null_resource.bootstrap]

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    command = <<-EOT
      set -euo pipefail

      ASDF_DIR="${data.external.home_dir.result.home}/.asdf"

      if [ -d "$ASDF_DIR" ]; then
        echo "[install_asdf] Diretório $ASDF_DIR já existe, pulando clone."
      else
        echo "[install_asdf] Clonando asdf para $ASDF_DIR..."
        git clone https://github.com/asdf-vm/asdf.git "$ASDF_DIR" --branch v0.14.0
      fi
    EOT
  }
}

# Adicionar plugins do asdf
resource "null_resource" "asdf_plugins" {
  depends_on = [null_resource.install_asdf]

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    command = <<-EOT
      set -euo pipefail

      echo "[asdf_plugins] Carregando asdf..."
      source "${data.external.home_dir.result.home}/.asdf/asdf.sh"

      declare -A PLUGINS=(
        [nodejs]="https://github.com/asdf-vm/asdf-nodejs.git"
        [python]="https://github.com/danhper/asdf-python.git"
        [elixir]="https://github.com/asdf-vm/asdf-elixir.git"
        [java]="https://github.com/halcyon/asdf-java.git"
        [kubectl]="https://github.com/asdf-community/asdf-kubectl.git"
        [helm]="https://github.com/Antiarchitect/asdf-helm.git"
      )

      for plugin in "${!PLUGINS[@]}"; do
        url="${PLUGINS[$plugin]}"
        if asdf plugin-list | grep -q "^${plugin}\$"; then
          echo "[asdf_plugins] Plugin '$plugin' já instalado."
        else
          echo "[asdf_plugins] Adicionando plugin '$plugin'..."
          asdf plugin-add "$plugin" "$url"
        fi
      done
    EOT
  }
}

# Instalar versões via asdf
resource "null_resource" "asdf_languages" {
  depends_on = [null_resource.asdf_plugins]

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    command = <<-EOT
      set -euo pipefail

      echo "[asdf_languages] Carregando asdf..."
      source "${data.external.home_dir.result.home}/.asdf/asdf.sh"

      PLUGINS=(
        nodejs
        python
        elixir
        java
        kubectl
        helm
      )

      for plugin in "${PLUGINS[@]}"; do
        echo "[asdf_languages] Instalando última versão de '$plugin'..."
        LATEST_VERSION="$(asdf latest "$plugin" 2>/dev/null || true)"

        if [ -z "$LATEST_VERSION" ]; then
          echo "[asdf_languages] Não foi possível descobrir a versão de '$plugin', pulando."
          continue
        fi

        if asdf list "$plugin" 2>/dev/null | grep -q "^[[:space:]]*$LATEST_VERSION\$"; then
          echo "[asdf_languages] Versão $LATEST_VERSION de '$plugin' já instalada."
        else
          asdf install "$plugin" "$LATEST_VERSION"
        fi

        echo "[asdf_languages] Definindo '$plugin' global=$LATEST_VERSION..."
        asdf global "$plugin" "$LATEST_VERSION"
      done

      echo "[asdf_languages] Rodando asdf reshim..."
      asdf reshim
    EOT
  }
}

# Instala Neovim separadamente baixando o .deb oficial
resource "null_resource" "install_neovim" {
  depends_on = [null_resource.bootstrap]

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    command = <<-EOT
      set -euo pipefail

      if command -v nvim &> /dev/null; then
          echo "[install_neovim] O comando 'nvim' já existe. Pulando a instalação para evitar conflitos."
      else
          echo "[install_neovim] Baixando pacote .deb do Neovim (estável)..."
          NVIM_DEB_PATH="/tmp/nvim-linux64.deb"
          curl -fL "https://github.com/neovim/neovim/releases/download/stable/nvim-linux64.deb" -o "$NVIM_DEB_PATH"

          echo "[install_neovim] Instalando Neovim via apt..."
          sudo apt-get install -y "$NVIM_DEB_PATH"

          echo "[install_neovim] Limpando arquivo .deb baixado..."
          rm -f "$NVIM_DEB_PATH"
      fi
    EOT
  }
}

# Configurar o symlink do Neovim após a sua instalação
resource "null_resource" "configure_nvim" {
  depends_on = [null_resource.install_neovim]

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    command = <<-EOT
      set -euo pipefail

      CONFIG_DIR="${data.external.home_dir.result.home}/.config"
      NVIM_SOURCE_DIR="${abspath(path.module)}/../nvim"
      NVIM_TARGET_DIR="$CONFIG_DIR/nvim"

      echo "[configure_nvim] Garantindo que o diretório $CONFIG_DIR exista..."
      mkdir -p "$CONFIG_DIR"

      echo "[configure_nvim] Criando symlink para a configuração do Neovim..."
      ln -sfT "$NVIM_SOURCE_DIR" "$NVIM_TARGET_DIR"
    EOT
  }
}

# Instalar Docker e configurar grupo
resource "null_resource" "install_docker" {
  depends_on = [null_resource.bootstrap]

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    command = <<-EOT
      set -euo pipefail

      if command -v docker &> /dev/null; then
        echo "[install_docker] Docker já parece estar instalado, pulando script de instalação."
      else
        echo "[install_docker] Instalando Docker com script oficial..."
        curl -fsSL https://get.docker.com | sudo sh
      fi

      echo "[install_docker] Adicionando usuário '$LOGNAME' ao grupo docker..."
      if ! getent group docker | grep -q "\b$LOGNAME\b"; then
        sudo usermod -aG docker "$LOGNAME"
        echo "[install_docker] Usuário adicionado. Para aplicar, faça logout/login ou rode: newgrp docker"
      else
        echo "[install_docker] Usuário '$LOGNAME' já está no grupo docker."
      fi
    EOT
  }
}
