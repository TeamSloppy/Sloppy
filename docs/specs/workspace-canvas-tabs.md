# Brainstorming in Canvas

In the project file browser, choose **New file → Canvas**. Use the plus beside an open board to create another. Open boards have separate tabs. Closing a tab leaves the board in the project.

Project boards save a versioned snapshot in `Canvases/<workspace-id>.canvas` after creation and each content transaction. The ID keeps two boards with the same title independent. Selecting the file opens the live workspace. Sloppy retains its transaction history and membership rules. Export downloads a copy named after the board.

Add Text, Document, Table or Image. Double-click text or a table cell to edit it. Drag the corner to resize a selected card, or choose its color from the selection toolbar. Existing sticky notes appear as Text and retain their IDs and links. Import reads Markdown, plain text, tab-separated tables and images from the device or project. Paste text, an image, a web link or spreadsheet cells directly onto the board.

Connect a right port to a left port. Selecting an Image opens the prompt, references, model and aspect controls. Generation invokes the selected agent's `images.generate` tool with the connected text, document, table and image material. The result replaces the selected image. Configure an explicit image provider under Settings to run the tool directly. Import remains available without generation.

The Electron renderer builds from the Dashboard sources. The browser check in `Dashboard/scripts/workspaceCanvasTabsTest.mjs` exercises two boards and both provider states with a fixture API.
