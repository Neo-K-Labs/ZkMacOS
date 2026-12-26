# Native build tools
brew "cmake"
brew "ninja"
brew "gcc"
brew "pkg-config"
brew "python@3.14"
brew "uv"

# Recoil still requires SDL2 at configure time. The macOS app bundles SDL3.
brew "sdl2"
brew "sdl3"
brew "devil"
brew "minizip"
brew "sevenzip"
brew "freetype"
brew "fontconfig"
brew "openal-soft"
brew "libogg"
brew "libvorbis"

# Mesa supplies Vulkan headers. build-mesa.sh builds the pinned libclc.
brew "meson"
brew "bison"
brew "llvm"
brew "spirv-tools"
brew "spirv-llvm-translator"
brew "vulkan-loader"
brew "molten-vk"

# Mono builds the legacy client used by the ARM64 .NET helper.
cask "mono-mdk"
brew "luajit"

# Release CI uses setup-dotnet, the runner's gh, and dmgbuild via uv.
if ENV["CI"] == "true"
  brew "ccache"
else
  cask "dotnet-sdk"
  brew "gh"
  brew "create-dmg"
end
