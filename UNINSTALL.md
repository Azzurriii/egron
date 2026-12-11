# Uninstall Egron

Egron has no Uninstall command yet. Follow these steps to remove it, or to start again from a clean install.

## 1. Free your Pro license (optional)

If you use Egron Pro and want to reuse the license on this Mac or on another one, open **Egron › Settings › Pro** and click **Deactivate**. If you plan to reinstall on this Mac, you can skip this step: the license stays in your Keychain.

## 2. Quit Egron

If you turned on encrypted DNS, first turn it off in **Egron › Settings › Protection**, so DNS lookups go back to your network's server at once. Then choose **Quit Egron** from the menu bar icon or the Egron menu. Rules keep applying while Egron is closed, until the filter extension is removed in the next step.

## 3. Remove the app and its filter extension

1. Open **Applications** in Finder and drag **Egron** to the Trash.
2. macOS says Egron has a system extension and asks for your password to remove it. Confirm.

The filter extension is now removed, and Egron no longer filters or monitors anything.

## 4. Remove the network filter, DNS proxy and login item

macOS usually removes these with the extension. Check that they are gone:

- **System Settings › Network › Filters**: if Egron is still listed, select it and remove it. Do the same for Egron's DNS proxy if it is listed there.
- **System Settings › General › Login Items & Extensions**: if Egron is listed under **Open at Login**, select it and click **−**.

## 5. Delete your rules and history (optional)

Skip this step if you want to keep your rules for a later reinstall.

In Finder, choose **Go › Go to Folder…** and move each of these to the Trash if it exists:

| Location | What it holds |
| --- | --- |
| `~/Library/Application Support/Egron` | Rules, profiles, blocklists, history and downloaded GeoIP databases |
| `~/Library/Preferences/io.egron.app.plist` | Preferences |
| `~/Library/Caches/io.egron.app` | Caches |
| `~/Library/Caches/io.egron.app.sparkle` | Update downloads |
| `~/Library/HTTPStorages/io.egron.app` | Network cache |
| `~/Library/HTTPStorages/io.egron.app.binarycookies` | Network cookies |

The filter extension saved its own copy of your rules (and your encrypted DNS server) in `/Library/Application Support/io.egron.app.filter`. Only an administrator can delete it. Go to `/Library/Application Support`, drag the `io.egron.app.filter` folder to the Trash and enter your password.

Or remove everything from Terminal:

```bash
rm -rf ~/Library/Application\ Support/Egron ~/Library/Caches/io.egron.app ~/Library/Caches/io.egron.app.sparkle ~/Library/HTTPStorages/io.egron.app ~/Library/HTTPStorages/io.egron.app.binarycookies
defaults delete io.egron.app
sudo rm -rf "/Library/Application Support/io.egron.app.filter"
```

To remove the Pro license as well, open **Keychain Access**, search for `Egron Pro license` and delete it.

## 6. Restart

Restart your Mac to make sure the old extension is no longer running. You can now install Egron again from the [latest release](https://github.com/Azzurriii/egron/releases/latest).
