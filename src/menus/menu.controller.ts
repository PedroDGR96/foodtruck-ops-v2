import { Controller, Get, Post, Param, Body } from "@nestjs/common";
import { MenuService } from "./menu.service.js";

@Controller("api/menus")
export class MenuController {
  constructor(private readonly menuService: MenuService) {}

  @Get() async getMenus() {
    const menus = await this.menuService.getAllMenus();
    return menus;
  }

  @Get("/:menuId") async getMenuById(menuId: string) {
    const menu = await this.menuService.getMenuById(menuId);
    if (!menu) {
      throw new BadRequestException("Menu not found");
    }
    return menu;
  }

  @Post() async createMenu(@Body() data: CreateMenuDto) {
    const menu = await this.menuService.createMenu(data);
    return menu;
  }
}