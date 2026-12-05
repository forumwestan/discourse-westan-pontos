# frozen_string_literal: true

RSpec.describe WestanPoints::Transaction do
  fab!(:user)

  %w[game_play game_prize].each do |kind|
    it "aceita lançamentos do tipo #{kind} (discourse-mini-games)" do
      wallet = WestanPoints::Wallet.for_user!(user)
      transaction =
        described_class.new(
          wallet: wallet,
          user: user,
          amount: kind == "game_play" ? -5 : 10,
          balance_after: 0,
          kind: kind,
          description: "Jogo",
        )
      expect(transaction).to be_valid
    end
  end
end
