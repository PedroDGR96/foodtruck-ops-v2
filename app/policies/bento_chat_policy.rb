class BentoChatPolicy < ApplicationPolicy
  def show?
    true
  end

  def create?
    true
  end

  def messages?
    true
  end
end
