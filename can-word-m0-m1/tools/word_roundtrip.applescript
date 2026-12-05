-- Run only on scratch copies. Pass an expected substring and a replacement paragraph if editing.
on run argv
    if (count argv) is not 2 and (count argv) is not 3 and (count argv) is not 4 then error "Usage: word_roundtrip.applescript PATH EXPECTED [--objects | PARAGRAPH NEW_TEXT]"
    set sourceFile to POSIX file (item 1 of argv)
    set sourceName to name of (info for sourceFile)
    set expectedText to item 2 of argv
    with timeout of 25 seconds
        tell application id "com.microsoft.Word"
            if (name of every document) contains sourceName then error "Scratch document name is already open"
            open sourceFile add to recent files false repair false
            set docRef to document sourceName
            try
                set bodyText to content of text object of docRef
                if bodyText does not contain expectedText then error "Expected text missing after opening"
                set objectReport to ""
                if (count argv) is 3 then
                    if (item 3 of argv) is not "--objects" then error "Unrecognized check"
                    if (count of shapes of docRef) is not 1 then error "Expected one editable floating picture"
                    if (count of tables of docRef) is not 1 then error "Expected one editable table"
                    set storedWidth to width of shape 1 of docRef
                    if storedWidth < 203 or storedWidth > 205 then error "Unexpected picture width in Word points"
                    set width of shape 1 of docRef to storedWidth + 1
                    if (width of shape 1 of docRef) < storedWidth + 0.9 then error "Word did not apply picture edit"
                    set objectReport to "; Word exposed one table and resized an editable floating picture of width " & storedWidth & " pt in memory"
                end if
                if (count argv) is 4 then
                    set paragraphNumber to (item 3 of argv) as integer
                    set content of text object of paragraph paragraphNumber of docRef to (item 4 of argv) & return
                    save docRef
                end if
                set wordVersion to version
                close docRef saving no
                return "Word " & wordVersion & " opened the document with repair=false and found the expected text" & objectReport
            on error messageText number errorCode
                close docRef saving no
                error messageText number errorCode
            end try
        end tell
    end timeout
end run
