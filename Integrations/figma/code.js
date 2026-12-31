figma.showUI(__html__, { width: 420, height: 300 });

const fields = ["id", "name", "type", "x", "y", "width", "height", "absoluteBoundingBox", "rotation", "opacity", "visible", "fills", "strokes", "strokeWeight", "strokeAlign", "cornerRadius", "rectangleCornerRadii", "clipsContent", "blendMode", "isMask", "effects", "characters", "fontSize", "fontWeight", "textAlignHorizontal", "layoutMode", "layoutWrap", "itemSpacing", "paddingTop", "paddingBottom", "paddingLeft", "paddingRight", "primaryAxisAlignItems", "counterAxisAlignItems", "layoutSizingHorizontal", "layoutSizingVertical", "layoutPositioning", "vectorPaths"];
const vectors = new Set(["VECTOR", "BOOLEAN_OPERATION", "STAR", "POLYGON", "LINE"]);

async function exportSelection() {
  const selection = figma.currentPage.selection;
  if (!selection.length) throw new Error("Select one or more layers first.");
  const images = {};
  let count = 0;
  async function visit(node, depth) {
    if (++count > 10000 || depth > 128) throw new Error("Selection is too large or nested too deeply.");
    const out = {};
    for (const key of fields) {
      try {
        const value = node[key];
        if (value !== undefined && value !== figma.mixed && typeof value !== "symbol") out[key] = value;
      } catch (_) { /* Some fields are not available on every node. */ }
    }
    if (node.type === "TEXT") {
      if (node.fontName !== figma.mixed) {
        out.fontFamily = node.fontName.family;
        out.fontStyle = node.fontName.style;
      } else {
        out.characterStyleOverrides = [1];
      }
    }
    for (const paint of Array.isArray(out.fills) ? out.fills : []) {
      if (paint.type === "IMAGE" && paint.imageHash && !images[paint.imageHash]) {
        const image = figma.getImageByHash(paint.imageHash);
        if (image) images[paint.imageHash] = figma.base64Encode(await image.getBytesAsync());
      }
    }
    if (vectors.has(node.type)) {
      const key = "vector:" + node.id;
      try {
        images[key] = figma.base64Encode(await node.exportAsync({ format: "PNG", constraint: { type: "SCALE", value: 2 } }));
        out.rasterImageRef = key;
      } catch (_) { /* The importer reports missing previews. */ }
    } else if ("children" in node) {
      out.children = [];
      for (const child of node.children) out.children.push(await visit(child, depth + 1));
    }
    return out;
  }
  const result = { format: "tango-figma-selection", version: 1, name: figma.currentPage.name, selection: [], images };
  for (const node of selection) result.selection.push(await visit(node, 0));
  return JSON.stringify(result);
}

figma.ui.onmessage = async message => {
  if (message.type === "export") {
    try { figma.ui.postMessage({ type: "export", json: await exportSelection() }); }
    catch (error) { figma.ui.postMessage({ type: "error", message: String(error.message || error) }); }
  } else if (message.type === "close") figma.closePlugin();
};
