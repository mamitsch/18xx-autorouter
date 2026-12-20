# frozen_string_literal: true

require 'spec_helper'
require 'engine/auto_router'

describe Engine::AutoRouter do
  let(:game) { Engine::Game::G1889::Game.new(%w[a b c]) }
  let(:corporation) { game.corporations.first }

  it 'under MRI, where JS::Error is undefined, lets an error that is not a StandardError escape #compute' do
    allow(game).to receive(:route_trains).and_raise(NotImplementedError, 'missing title hook')

    expect { described_class.new(game).compute(corporation) }.to raise_error(NotImplementedError, 'missing title hook')
  end

  describe '#path with routes passed in' do
    let(:game) { Engine::Game.load(JSON.parse(File.read('public/fixtures/1889/962.json')), at_action: 374) }
    let(:corporation) { game.round.active_step.current_entity }
    let(:trains) { game.route_trains(corporation).sort_by(&:price) }
    let(:passed_train) { trains.last }
    let(:other_train) { trains.first }
    let(:passed_route) { described_class.new(game).path(trains, corporation).first[passed_train].first }

    def bitfields_overlap?(a, b)
      a.zip(b).any? { |x, y| (x.to_i & y.to_i).nonzero? }
    end

    it "keeps the passed-in route as its train's only candidate and walks the other trains around it" do
      train_routes, timed_out = described_class.new(game).path(trains, corporation, routes: [passed_route])

      expect(timed_out).to be(false)
      expect(train_routes[passed_train].size).to eq(1)
      expect(train_routes[passed_train].first).to equal(passed_route)
      expect(train_routes[other_train]).not_to be_empty
      train_routes[other_train].each do |route|
        expect(route.paths & passed_route.paths).to be_empty
        expect(bitfields_overlap?(route.bitfield, passed_route.bitfield)).to be(false)
      end
    end
  end

  describe '#path when the family search takes too long' do
    let(:game) { Engine::Game.load(JSON.parse(File.read('public/fixtures/1889/962.json')), at_action: 374) }
    let(:corporation) { game.round.active_step.current_entity }
    let(:trains) { game.route_trains(corporation).sort_by(&:price) }

    it 'gives the rest of its time to the path walk' do
      allow(game).to receive(:auto_router_families?).and_return(true)
      router = described_class.new(game)
      allow(router).to receive(:path_walk_seconds).and_return(6)

      train_routes, timed_out = router.path(trains, corporation, path_timeout: 10)

      expect(router.families_used).to be(false)
      expect(timed_out).to be(false)
      trains.each { |train| expect(train_routes[train]).not_to be_empty }
    end
  end

  describe '#compute while the path walk runs' do
    let(:game) { Engine::Game.load(JSON.parse(File.read('public/fixtures/1889/962.json')), at_action: 374) }
    let(:corporation) { game.round.active_step.current_entity }
    let(:router) { described_class.new(game) }
    let(:previews) { [] }
    let(:frames) { [] }

    before do
      stub_const('Engine::AutoRouter::PREVIEW_SECONDS', 0)
      stub_const('Engine::AutoRouter::FRAME_SLICE_SECONDS', 0.000_001)
      allow(router).to receive(:next_frame) { |&block| frames << block }
      allow(router).to receive(:route)
    end

    it 'shows the best routes found so far, one per train and without overlap, each time they improve' do
      router.compute(corporation, callback: ->(routes) { previews << routes })
      frames.shift.call until frames.empty?

      expect(previews).not_to be_empty
      revenues = previews.map { |routes| game.routes_revenue(routes) }
      expect(revenues).to eq(revenues.uniq.sort)
      previews.last.combination(2).each do |a, b|
        expect(a.paths & b.paths).to be_empty
      end
      expect(router).to have_received(:route)
    end
  end
end
