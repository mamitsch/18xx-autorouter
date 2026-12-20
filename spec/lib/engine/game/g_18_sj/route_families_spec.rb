# frozen_string_literal: true

require 'spec_helper'
require './spec/support/route_family_helpers'

describe Engine::Game::G18SJ::Game do
  include RouteFamilyHelpers

  it 'follows legs to cities outside the cached connected nodes' do
    data = JSON.parse(File.read('public/fixtures/18SJ/167041.json', encoding: 'UTF-8'))
    game = Engine::Game.load(data, at_action: 0)
    game.class.filtered_actions(data['actions']).first.compact.each do |action|
      next if %w[undo redo].include?(action['type'])
      break if action['id'] == 975

      game.process_action(action)
    end
    corporation = game.round.active_step.current_entity
    trains = game.route_trains(corporation)
    router = Engine::AutoRouter.new(game)
    routes, = router.path(trains, corporation)

    expect(router.families_used).to be(true)
    expect(routes[trains.first].map(&:revenue).max).to eq(750)
  end
end
