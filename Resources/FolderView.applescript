on splitText(t, d)
    set od to AppleScript's text item delimiters
    set AppleScript's text item delimiters to d
    set r to text items of t
    set AppleScript's text item delimiters to od
    return r
end splitText

on dumpColumns(w)
    set rowsText to ""
    tell application "Finder"
        set opts to list view options of w
        set namesFound to name of every column of opts
        repeat with n from 1 to count namesFound
            set c to column n of opts
            if n > 1 then set rowsText to rowsText & ";"
            set rowsText to rowsText & (item n of namesFound as text) & "," & (index of c) & "," & (visible of c) & "," & (width of c)
        end repeat
    end tell
    return rowsText
end dumpColumns

on applyColumns(w, encoded)
    if encoded is "-" then return
    set rowsToApply to my splitText(encoded, ";")
    tell application "Finder"
        set opts to list view options of w
        set namesFound to name of every column of opts
        if (count rowsToApply) is not (count namesFound) then error "changed columns"
        set edits to {}
        repeat with n from 1 to count namesFound
            set c to column n of opts
            set fieldsFound to my splitText(item n of rowsToApply, ",")
            if (count fieldsFound) is not 4 then error "invalid column"
            if (item n of namesFound as text) is not item 1 of fieldsFound then error "unknown column"
            if (index of c) is not (item 2 of fieldsFound as integer) then error "column order changed"
            set showColumn to item 3 of fieldsFound is "true"
            if (not showColumn) and item n of namesFound is name column then error "name required"
            set pixels to item 4 of fieldsFound as integer
            if pixels is not (width of c) and (pixels < (minimum width of c) or pixels > (maximum width of c)) then error "invalid width"
            set end of edits to {showColumn, pixels}
        end repeat
        repeat with n from 1 to count edits
            set c to column n of opts
            set {showColumn, pixels} to item n of edits
            if (visible of c) is not showColumn then set visible of c to showColumn
            if (width of c) is not pixels then set width of c to pixels
        end repeat
    end tell
end applyColumns

on describeWindow(w)
    tell application "Finder"
        set place to POSIX path of (target of w as alias)
        set modeCode to current view of w
        set iconPixels to 0
        set sortKey to "-"
        set ascending to "-"
        set columnsText to "-"
        if modeCode is icon view then
            set viewName to "icons"
            set iconPixels to icon size of icon view options of w
        else if modeCode is list view then
            set viewName to "list"
            set sortCol to sort column of list view options of w
            set sortKey to name of sortCol as text
            set ascending to sort direction of sortCol as text
            set columnsText to my dumpColumns(w)
        else if modeCode is column view then
            set viewName to "columns"
        else
            error "unsupported"
        end if
        return (id of w as text) & tab & viewName & tab & iconPixels & tab & sortKey & tab & ascending & tab & columnsText & tab & place
    end tell
end describeWindow

on run argv
    with timeout of 5 seconds
        tell application "Finder"
            if (count Finder windows) is 0 then error "open folder first"
            set w to Finder window id (id of front Finder window)
            set observed to my describeWindow(w)
            if (count argv) is 0 then return observed
            considering case, diacriticals, white space and punctuation
                if (count argv) is not 6 or observed is not item 1 of argv then error "changed"
            end considering
            set viewName to item 2 of argv
            if viewName is "icons" then
                set pixels to item 3 of argv as integer
                if pixels < 16 or pixels > 512 then error "invalid size"
                set current view of w to icon view
                set icon size of icon view options of w to pixels
            else if viewName is "list" then
                set keyName to item 4 of argv
                set sortOrder to item 5 of argv
                set foundColumn to missing value
                set columnNames to name of every column of list view options of w
                repeat with n from 1 to count columnNames
                    if (item n of columnNames as text) is keyName then set foundColumn to column n of list view options of w
                end repeat
                if foundColumn is missing value then error "unsupported column"
                if sortOrder is (normal as text) then
                    set directionCode to normal
                else if sortOrder is (reversed as text) then
                    set directionCode to reversed
                else
                    error "unsupported direction"
                end if
                set current view of w to list view
                my applyColumns(w, item 6 of argv)
                set sort column of list view options of w to foundColumn
                set sort direction of foundColumn to directionCode
            else if viewName is "columns" then
                set current view of w to column view
            else
                error "unsupported view"
            end if
            return my describeWindow(w)
        end tell
    end timeout
end run
