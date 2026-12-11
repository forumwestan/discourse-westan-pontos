# frozen_string_literal: true

module WestanPoints
  # Quanto o membro ganhou e perdeu nos jogos (plugin discourse-mini-games), a partir do extrato.
  # Ganhou = prêmios recebidos. Perdeu = pontos usados em jogadas.
  module GameSummary
    SOURCE_TYPE = "MiniGameRound"
    DESCRIPTION_PREFIX = /\A(?:Jogo|Prêmio): /

    def self.for(user:)
      games = games_for(user)
      can_play = can_play?(user)
      won = games.sum { |game| game[:won] }
      lost = games.sum { |game| game[:lost] }

      {
        visible: can_play || games.any?,
        can_play: can_play,
        won: won,
        lost: lost,
        net: won - lost,
        plays: games.sum { |game| game[:plays] },
        games: games
      }
    end

    # Lançamentos novos (game_play/game_prize) e antigos (redemption/adjustment) têm a mesma origem,
    # por isso a soma não depende do tipo.
    def self.games_for(user)
      rows =
        Transaction
          .active
          .where(user_id: user.id, source_type: SOURCE_TYPE)
          .group(:description)
          .pluck(
            :description,
            Arel.sql("SUM(CASE WHEN amount > 0 THEN amount ELSE 0 END)"),
            Arel.sql("SUM(CASE WHEN amount < 0 THEN -amount ELSE 0 END)"),
            Arel.sql("SUM(CASE WHEN amount < 0 THEN 1 ELSE 0 END)")
          )

      rows
        .group_by { |description, *| description.sub(DESCRIPTION_PREFIX, "") }
        .map do |name, entries|
          won = entries.sum { |entry| entry[1].to_i }
          lost = entries.sum { |entry| entry[2].to_i }
          { name: name, won: won, lost: lost, net: won - lost, plays: entries.sum { |entry| entry[3].to_i } }
        end
        .sort_by { |game| [-game[:plays], game[:name]] }
    end

    # Durante o modo só equipe, os demais membros não veem o item.
    def self.can_play?(user)
      return false unless defined?(::DiscourseMiniGames::Eligibility) && SiteSetting.mini_games_enabled

      ::DiscourseMiniGames::Eligibility.check!(user)
      true
    rescue ::DiscourseMiniGames::Errors::NotAllowed
      false
    end

    private_class_method :games_for, :can_play?
  end
end
