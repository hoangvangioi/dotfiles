# Dotfiles for Arch Linux & i3-wm

Personal Arch Linux dotfiles featuring i3-wm, Polybar, Rofi, Neovim, and the Dracula theme.

---

## System Configuration

| Component | Program | Package |
|-----------|---------|---------|
| **Window Manager** | [i3-wm](https://i3wm.org) | `i3-wm` |
| **Compositor** | [picom](https://github.com/yshui/picom) | `picom` |
| **Terminal Emulator** | [Alacritty](https://github.com/alacritty/alacritty) | `alacritty` |
| **Shell** | [Zsh](https://www.zsh.org) + [Starship](https://starship.rs) | `zsh`, `starship` |
| **Status Bar** | [Polybar](https://github.com/polybar/polybar) | `polybar` |
| **Application Launcher** | [Rofi](https://github.com/davatorium/rofi) | `rofi` |
| **Notification Daemon** | [Dunst](https://github.com/dunst-project/dunst) | `dunst` |
| **Text Editor** | [Neovim](https://neovim.io) | `neovim` |
| **File Manager** | [Nemo](https://github.com/linuxmint/nemo) | `nemo` |
| **Display Manager** | [SDDM](https://github.com/sddm/sddm) | `sddm` |
| **Input Method** | [Fcitx5](https://github.com/fcitx/fcitx5) + [Bamboo](https://github.com/fcitx/fcitx5-bamboo) | `fcitx5-bamboo` |
| **System Info** | [Fastfetch](https://github.com/fastfetch-cli/fastfetch) | `fastfetch` |
| **System Monitor** | [btop](https://github.com/aristocratos/btop) | `btop` |
| **Audio Server** | [PipeWire](https://pipewire.org) | `pipewire` |
| **GTK Theme** | [Dracula](https://draculatheme.com/gtk) | `dracula-gtk-theme` |

---

## Showcase

| **Feature**        | **Screenshot**                        |
| ------------------ | ------------------------------------- |
| **btop**           | ![](./screenshots/btop.png)           |
| **Dunst**          | ![](./screenshots/dunst.png)          |
| **nemo**           | ![](./screenshots/nemo.png)           |
| **Rofi launcher**  | ![](./screenshots/rofi-launcher.png)  |
| **Rofi powermenu** | ![](./screenshots/rofi-powermenu.png) |
| **i3lock-color**   | ![](./screenshots/i3lock-color.png)   |
| **sddm**           | ![](./screenshots/sddm.png)           |
| **Polybar**        | ![](./screenshots/polybar.png)        |
| **Alacritty**      | ![](./screenshots/alacritty.png)      |
| **Neovim**         | ![](./screenshots/neovim.png)         |
| **Fastfetch**      | ![](./screenshots/fastfetch.png)      |

---

## Installation

```sh
curl -LsS https://arch.hoangvangioi.com | bash
```

> **Note:** This method requires `curl`. Install it with `sudo pacman -S curl`.

The installer opens an interactive [gum](https://github.com/charmbracelet/gum)
checklist (auto-installed if missing): press **x** to toggle options,
**Ctrl+A** to select all, and **Enter** to install.

---

## Contributing

We welcome contributions! If you have suggestions or improvements, please submit issues or pull requests.

---

## License

This project is licensed under the MIT License. See the [LICENSE](LICENSE) file for details.

---

Thank you for using and contributing to this dotfiles setup!
