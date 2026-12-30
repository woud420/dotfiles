-- Match the invoking TTY even if focus changes. Preserve manual renames.
on run args
    set device to item 1 of args
    set labelText to item 2 of args
    with timeout of 1 second
        tell application "Ghostty"
            repeat with win in windows
                repeat with paneTab in tabs of win
                    if device is in (get tty of terminals of paneTab) then
                        set oldTitle to name override of paneTab
                        if oldTitle is missing value then set oldTitle to ""
                        if (count args) is 2 then
                            set name override of paneTab to labelText
                            return oldTitle
                        else if oldTitle is labelText then
                            set name override of paneTab to item 3 of args
                        end if
                        return
                    end if
                end repeat
            end repeat
        end tell
    end timeout
    error "No matching Ghostty tab"
end run
