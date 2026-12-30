-- The tab follows the focused terminal. Each split owns its own override.
on run args
    set device to item 1 of args
    set labelText to item 2 of args
    with timeout of 1 second
        tell application "Ghostty"
            repeat with win in windows
                repeat with pane in terminals of win
                    if tty of pane is device then
                        set oldTitle to name override of pane
                        if oldTitle is missing value then set oldTitle to ""
                        if (count args) is 2 then
                            set name override of pane to labelText
                            return oldTitle
                        else if oldTitle is labelText then
                            set name override of pane to item 3 of args
                        end if
                        return
                    end if
                end repeat
            end repeat
        end tell
    end timeout
    error "No matching Ghostty terminal"
end run
