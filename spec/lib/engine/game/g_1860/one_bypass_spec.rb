# frozen_string_literal: true

require 'spec_helper'

describe Engine::Game::G1860::Game do
  let(:game) { described_class.new(%w[a b c]) }
  let(:routes) { [instance_double(Engine::Route), instance_double(Engine::Route)] }

  it 'lets only one train of a run bypass a tokened-out city' do
    allow(game).to receive(:tokened_out?).and_return(true)
    expect { game.check_one_bypass(routes) }.to raise_error(Engine::GameError, /Only one train/)
  end

  it 'accepts a run in which one train bypasses a tokened-out city' do
    allow(game).to receive(:tokened_out?).and_return(true, false)
    expect { game.check_one_bypass(routes) }.not_to raise_error
  end
end
