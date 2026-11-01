import { IsOptional, IsString } from "class-validator";

export class CreateMenuDto {
  @IsString()
  title: string;

  @IsString()
  description?: string;

  @IsString()
  imageUrl?: string;
}

export class UpdateMenuDto {
  @IsOptional()
  @IsString()
  title?: string;

  @IsOptional()
  @IsString()
  description?: string;

  @IsOptional()
  @IsString()
  imageUrl?: string;
}

export class MenuItemResponseDto {
  id: string;
  name: string;
  price: number;
  isAvailable: boolean;
}