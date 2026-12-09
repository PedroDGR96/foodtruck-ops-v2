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

  def status?
    true
  end

  def speech?
    true
  end

  def transcribe?
    true
  end

  def look?
    true
  end

  def files?
    true
  end

  def upload?
    true
  end

  def download?
    true
  end

  def memory_mode?
    true
  end
end
