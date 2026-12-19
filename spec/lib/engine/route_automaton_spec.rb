# frozen_string_literal: true

require 'spec_helper'
require 'engine/auto_router'

describe Engine::RouteAutomaton do
  def route_keys(train_routes)
    train_routes.to_h do |train, routes|
      [train.name, routes.map do |route|
        [route.revenue, route.paths.map do |path|
          [path.hex.id, path.tile.paths.index(path)]
        end.sort]
      end.sort]
    end
  end

  def compare_at_every_run(fixture)
    data = JSON.parse(File.read(fixture))
    walking = Engine::Game.load(data, at_action: 0)
    automaton = Engine::Game.load(data, at_action: 0)
    allow(walking).to receive(:autoroute_automaton?).and_return(false)
    searches = 0
    walking.class.filtered_actions(data['actions']).first.compact.each do |action|
      next if %w[undo redo].include?(action['type'])

      if action['type'] == 'run_routes'
        corporation = walking.round.active_step.current_entity
        trains = walking.route_trains(corporation).sort_by(&:price)
        unless trains.empty?
          expected, = Engine::AutoRouter.new(walking).path(trains, corporation)
          other = automaton.round.active_step.current_entity
          router = Engine::AutoRouter.new(automaton)
          found, = router.path(automaton.route_trains(other).sort_by(&:price), other)
          expect(router.automaton_used).to be(true)
          expect(route_keys(found)).to eq(route_keys(expected)), "action #{action['id']}"
          searches += 1
        end
      end
      walking.process_action(action)
      automaton.process_action(action)
    end
    searches
  end

  it 'gives the auto-router the same routes as the path walk at every run in a game of 1889' do
    expect(compare_at_every_run('public/fixtures/1889/962.json')).to be > 40
  end

  it 'gives the auto-router the same routes as the path walk at every run in a game of 1830' do
    expect(compare_at_every_run('public/fixtures/1830/26855.json')).to be > 40
  end

  it 'lets the path walk run when the map has something the automaton does not support' do
    game = Engine::Game.load(JSON.parse(File.read('public/fixtures/1889/962.json')), at_action: 374)
    corporation = game.round.active_step.current_entity
    trains = game.route_trains(corporation).sort_by(&:price)
    expected, = Engine::AutoRouter.new(game).path(trains, corporation)
    allow(game.route_automaton).to receive(:update).and_raise(described_class::Unsupported, 'junctions')

    router = Engine::AutoRouter.new(game)
    found, = router.path(trains, corporation)

    expect(router.automaton_used).to be(false)
    expect(route_keys(found)).to eq(route_keys(expected))
  end

  it 'stops at its limit of partial routes' do
    game = Engine::Game.load(JSON.parse(File.read('public/fixtures/1889/962.json')), at_action: 374)
    automaton = described_class.new(game, max_partial_routes: 10)

    expect { automaton.update([[4, 4]]) }.to raise_error(described_class::TooManyRoutes)
    expect { automaton.update([[4, 4]]) }.to raise_error(described_class::TooManyRoutes)
  end

  it 'falls back to the path walk above the route memory and tries again with more memory' do
    game = Engine::Game.load(JSON.parse(File.read('public/fixtures/1889/962.json')), at_action: 374)
    corporation = game.round.active_step.current_entity
    trains = game.route_trains(corporation).sort_by(&:price)
    expected, = Engine::AutoRouter.new(game).path(trains, corporation)
    game.instance_variable_set(:@route_automaton, nil)

    small = Engine::AutoRouter.new(game)
    found, = small.path(trains, corporation, route_memory: 0.001)
    larger = Engine::AutoRouter.new(game)
    again, = larger.path(trains, corporation, route_memory: 1)

    expect(small.automaton_used).to be(false)
    expect(route_keys(found)).to eq(route_keys(expected))
    expect(larger.automaton_used).to be(true)
    expect(route_keys(again)).to eq(route_keys(expected))
  end

  it 'is used only by titles that ask for it' do
    expect(Engine::Game::G1889::Game.new(%w[a b c]).autoroute_automaton?).to be(true)
    expect(Engine::Game::G1817NA::Game.new(%w[a b c]).autoroute_automaton?).to be(false)
  end
end
