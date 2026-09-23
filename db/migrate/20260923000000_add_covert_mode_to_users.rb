class AddCovertModeToUsers < ActiveRecord::Migration[8.0]
  def change
    add_column :users, :covert_mode, :boolean, null: false, default: false
  end
end
