cask "obadh" do
  version "1.0"
  sha256 "0000000000000000000000000000000000000000000000000000000000000000"

  url "https://github.com/unmukto-org/obadh-macos/releases/download/v#{version}/Obadh.dmg"
  name "Obadh"
  desc "Input method for typing Bangla in Roman letters"
  homepage "https://obadh.unmukto.org/"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: :sequoia

  input_method "Obadh.app"

  # Registers the input source now rather than at the next login.
  postflight do
    system_command "#{Dir.home}/Library/Input Methods/Obadh.app/Contents/MacOS/Obadh",
                   args: ["--register"]
  end

  uninstall signal: [["TERM", "org.unmukto.inputmethod.obadh"]]

  zap trash: "~/Library/Preferences/org.unmukto.inputmethod.obadh.plist"

  caveats <<~EOS
    Add Obadh in System Settings > Keyboard > Input Sources > Edit, with +,
    under Bangla. Then press the Globe key or Control-Space to switch to it.
  EOS
end
