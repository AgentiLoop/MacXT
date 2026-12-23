# SharedClipboard: specification

Written for MacXT in December 2026. The idea, and starting the guest's side by loginwindow's default
"Workspace" (loginwindow(8)), are MacXT2's (9befd30, e8dbbbd), whose code the author had read; the protocol,
the program and the code are new.

## 1. What it is
The guest's program (`Guest/SharedClipboard`) keeps one TCP connection to 10.7.4.1 port 3336 and waits.

## 2. What was copied
Up to three forms: Rich Text (R), a TIFF picture (I), text (T) in NeXTSTEP's encoding with line feeds. An
item is its letter, its length in four bytes and itself; E ends them. At most 16 MB each.

## 3. Messages
The Mac: "MacXTclp" at first; `P` and items: put them on the pasteboard; `G`: what was copied?; `Q`: end,
another program has taken over. The guest: `H` and a version at first; `K`: it has them; `C` and items; `N`:
nothing new. The Mac keeps what it offered until `K`, for a guest started again has a new connection
and never answers on the old one. Whoever says anything else is not listened to any more.

## 4. When
To the guest: when its window comes to the front, if the Mac's clipboard changed; not if it is marked
org.nspasteboard.ConcealedType or TransientType. From the guest: 0.4 s after Command-C or Command-X, and when
the window is left; dropped if the Mac's clipboard changed after the question.

## 5. Forms
Rich Text to the guest names Helvetica, Times-Roman and Courier and says a stretch's whole style each time; light
text gets the usual color. Pictures are sent as uncompressed TIFF of 8-bit red, green and blue, at one pixel to
a point, at most 2048 on a side. Text and picture together: the text alone goes.

## 6. Tests
`SharedClipboardGuestTests` (opt-in, nothing on the Mac's screen) passed with NeXTSTEP 3.3 and OPENSTEP 4.2.
