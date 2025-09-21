//
//  AssistantService.swift
//  Valdis
//
//  Created by super on 21.09.2025.
//


import Foundation
import Combine

@MainActor
public final class AssistantService: ObservableObject {

  public enum State: Equatable {
    case idle
    case speaking
    case cancelling
    case error(String)
  }

  @Published public private(set) var state: State = .idle

  // Голый конструктор — без зависимостей, подключим позже
  public init() { }
}
    