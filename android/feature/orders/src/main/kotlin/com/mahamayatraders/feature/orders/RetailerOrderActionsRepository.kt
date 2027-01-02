package com.mahamayatraders.feature.orders

import com.mahamayatraders.core.common.AppResult
import com.mahamayatraders.core.common.map
import com.mahamayatraders.core.network.ApiCallExecutor
import com.mahamayatraders.core.network.MaharaniApi
import com.mahamayatraders.core.network.dto.MobileOrderActionRequestDto
import javax.inject.Inject
import javax.inject.Singleton

interface RetailerOrderActionsRepository {
  suspend fun cancelOrder(orderId: String, reason: String): AppResult<Unit>
  suspend fun requestReturn(orderId: String, reason: String): AppResult<String>
}

@Singleton
class NetworkRetailerOrderActionsRepository @Inject constructor(
  private val api: MaharaniApi,
  private val executor: ApiCallExecutor,
) : RetailerOrderActionsRepository {
  override suspend fun cancelOrder(orderId: String, reason: String): AppResult<Unit> =
    executor.executeEnvelope { api.cancelOrder(orderId, MobileOrderActionRequestDto(reason)) }.map { Unit }

  override suspend fun requestReturn(orderId: String, reason: String): AppResult<String> =
    executor.executeEnvelope { api.requestOrderReturn(orderId, MobileOrderActionRequestDto(reason)) }.map { it.id }
}
