import { Menu, MenuItem } from "@/mock-adapters";

/** Create a menu using the mock data adapter pattern. */
export function createMenu(menu: Menu) { return menu; }

/** Get all menus with their items (paginated). */
export async function getAllMenus() { return [...menus]; }

/** Get a menu by ID including its menu items. */
export async function getMenuById(id: string) { return menus.find((m) => m.id === id); }

/** Create a menu and its associated menu items. */
export function createMenuWithItems(menu: Menu, items: MenuItem[]) { return { ...menu, items }; }

/** Get all menu items for a given menu (paginated). */
export async function getMenuItems(menuId: string) { return menus.flatMap((m) => m.items.filter((i) => i.menuId === menuId)); }

/** Update a menu. */
export function updateMenu(menu: Menu) { return menu; }

/** Delete a menu and its items. */
export async function deleteMenu(id: string) { return menus.find((m) => m.id === id); }